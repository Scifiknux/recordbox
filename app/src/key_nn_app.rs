//! Enhanced (beta) key analysis in the app: recordbox's own option, not part of rekordbox.
//!
//! Preferences > Analysis > Key Analysis chooses the detector: "rekordbox-compatible" (the
//! default), Enhanced (beta), or Enhanced with a 12-pitch check. The latter two
//! use the same local model. Keep all the estimates from the last scan so
//! switching to an available one never needs a new scan. A key the user chose, a key kept from a file tag,
//! an imported key and a locked track are never swapped.
//!
//! The model is downloaded only when the user chooses Enhanced (no network use before). If the
//! download fails the app says why and goes back to rekordbox-compatible analysis.

use crate::app::App;
use crate::model::{key_name, Track};
use crate::theme::*;
use crate::ui_kit as kit;
use eframe::egui::{self, Rect, Sense, Ui};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

/// Preferences of this feature (`Prefs::key_nn`).
#[derive(Clone, Debug, Default, Serialize, Deserialize, PartialEq)]
#[serde(default)]
pub struct KeyNnPrefs {
    /// 0 = rekordbox-compatible, 1 = Enhanced, 2 = Enhanced with pitch checks.
    pub mode: u8,
}

impl KeyNnPrefs {
    pub fn enhanced(&self) -> bool {
        matches!(self.mode, 1 | 2)
    }

    pub fn pitch_check(&self) -> bool {
        self.mode == 2
    }
}

/// One track's keys from its last analysis.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Stored {
    pub rb_key: i32,
    pub nn_key: i32,
    pub conf: f32,
    pub pitch: Option<(i32, f32)>,
    /// The analysis set the track's key (false when a chosen, tag or locked key was kept): only
    /// then does switching the detector swap it.
    pub applied: bool,
}

enum Msg {
    Progress(u64, u64),
    Done(Result<(), String>),
}

/// App state of this feature (`App::keynn`).
#[derive(Default)]
pub struct KeyNnState {
    /// track id -> both keys (the `key_nn` table, loaded at the first frame).
    pub stored: HashMap<i64, Stored>,
    loaded: bool,
    started: bool,
    ready: bool,
    pub downloading: Option<(u64, u64)>,
    pub error: Option<String>,
    rx: Option<crossbeam_channel::Receiver<Msg>>,
    cancel: Arc<AtomicBool>,
}

impl Drop for KeyNnState {
    fn drop(&mut self) {
        self.cancel.store(true, Ordering::Relaxed);
    }
}

const MODES: [&str; 3] = ["rekordbox-compatible", "Enhanced (beta)", "Enhanced · 12 pitches (beta)"];

pub const TIP: &str = "Enhanced listens for the key across the whole track. The 12-pitch option also checks the song in every key and combines the answers. It takes longer and leaves your audio untouched.\n\nOn 599 labelled tracks, the compatible setting matched 60%, Enhanced 67% and the 12-pitch check 68%.\n\nBoth Enhanced options use the same MusicalKeyCNN model. The first use downloads 1.9 MB from GitHub and verifies it. Your music stays on this Mac.\n\nSwitching uses existing results and keeps manual, imported and locked keys. Select tracks and use Track > Analyze Key to run a new check. This replaces unlocked keys on the selected tracks.";

const CAUTION: Tc = tc(0xE04848, 0xC03030);

/// Made when the first result is stored: a library that never used Enhanced has no such table.
fn store_keys(db: &crate::db::Db, id: i64, s: Stored) -> rusqlite::Result<()> {
    let tx = db.conn.unchecked_transaction()?;
    tx.execute_batch(
        "CREATE TABLE IF NOT EXISTS key_nn(
            track_id INTEGER PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
            rb_key INTEGER NOT NULL, nn_key INTEGER NOT NULL, conf REAL NOT NULL,
            applied INTEGER NOT NULL, model TEXT NOT NULL
        );",
    )?;
    // REPLACE removes any older pitch check through the foreign key.
    // A regular Enhanced scan never inherits votes from a previous file.
    tx.execute(
        "INSERT OR REPLACE INTO key_nn(track_id, rb_key, nn_key, conf, applied, model)
         VALUES(?1, ?2, ?3, ?4, ?5, ?6)",
        rusqlite::params![id, s.rb_key, s.nn_key, s.conf as f64, s.applied, crate::key_nn::MODEL.id],
    )?;
    if let Some((key, conf)) = s.pitch {
        tx.execute_batch(
            "CREATE TABLE IF NOT EXISTS key_nn_pitch(
                track_id INTEGER PRIMARY KEY REFERENCES key_nn(track_id) ON DELETE CASCADE,
                pitch_key INTEGER NOT NULL, confidence REAL NOT NULL
            );",
        )?;
        tx.execute(
            "INSERT INTO key_nn_pitch(track_id,pitch_key,confidence) VALUES(?1,?2,?3)",
            rusqlite::params![id, key, conf as f64],
        )?;
    }
    tx.commit()
}

fn read_keys(db: &crate::db::Db) -> rusqlite::Result<HashMap<i64, Stored>> {
    let exists: bool = db.conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='key_nn')",
        [],
        |r| r.get(0),
    )?;
    if !exists {
        return Ok(HashMap::new());
    }
    let pitch: bool = db.conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type='table' AND name='key_nn_pitch')",
        [],
        |r| r.get(0),
    )?;
    let sql = if pitch {
        "SELECT k.track_id,rb_key,nn_key,conf,applied,p.pitch_key,p.confidence
         FROM key_nn k LEFT JOIN key_nn_pitch p ON k.track_id=p.track_id WHERE k.model=?1"
    } else {
        "SELECT track_id,rb_key,nn_key,conf,applied,NULL,NULL FROM key_nn WHERE model=?1"
    };
    let mut st = db.conn.prepare(sql)?;
    let rows = st.query_map([crate::key_nn::MODEL.id], |r| {
        Ok((
            r.get(0)?,
            Stored {
                rb_key: r.get(1)?,
                nn_key: r.get(2)?,
                conf: r.get::<_, f64>(3)? as f32,
                applied: r.get(4)?,
                pitch: r.get::<_, Option<i32>>(5)?.zip(r.get::<_, Option<f32>>(6)?),
            },
        ))
    })?;
    rows.collect()
}

fn load(app: &mut App) -> bool {
    app.keynn.loaded = true;
    match read_keys(&app.db) {
        Ok(m) => {
            app.keynn.stored = m;
            true
        }
        Err(e) => {
            app.keynn.stored.clear();
            app.toast_err(format!("Could not read the saved key estimates ({e})."));
            false
        }
    }
}

/// Track ids can be reused after a deletion. The database removes the pair on
/// delete, so refresh the in-memory view after a library reload as well.
pub fn refresh(app: &mut App) {
    if app.keynn.loaded {
        load(app);
    }
}

pub fn forget(app: &mut App, id: i64) {
    if !app.keynn.loaded && !load(app) {
        return;
    }
    if app.keynn.stored.contains_key(&id) {
        match app.db.conn.execute("DELETE FROM key_nn WHERE track_id=?1", [id]) {
            Ok(_) => {
                app.keynn.stored.remove(&id);
            }
            Err(e) => app.toast_err(format!("Could not clear the previous key estimates ({e}).")),
        }
    }
}

/// Only a fresh result that was actually applied can replace a stored pair.
/// A background analysis that kept an existing key leaves its provenance alone.
pub fn record(app: &mut App, id: i64, rb_key: i32, nn: crate::key_nn::NnKey, applied: bool) {
    if !app.keynn.loaded && !load(app) {
        return;
    }
    if !applied && app.keynn.stored.contains_key(&id) {
        return;
    }
    let s = Stored {
        rb_key,
        nn_key: nn.key,
        conf: nn.conf,
        pitch: nn.pitch,
        applied,
    };
    match store_keys(&app.db, id, s) {
        Ok(()) => {
            app.keynn.stored.insert(id, s);
        }
        Err(e) => app.toast_err(format!("Could not save both key estimates ({e}).")),
    }
}

/// The key an analysis result gives the track under the current preference.
pub fn chosen_key(p: &KeyNnPrefs, rb_key: i32, nn: Option<crate::key_nn::NnKey>) -> i32 {
    let Some(n) = nn.filter(|_| p.enhanced()) else { return rb_key };
    if p.pitch_check() {
        if let Some((key, _)) = n.pitch.filter(|(k, _)| (0..24).contains(k)) {
            return key;
        }
    }
    if (0..24).contains(&n.key) { n.key } else { rb_key }
}

/// Whether the analysis should run the network.
pub fn analysis_flag(app: &App) -> bool {
    app.prefs.key_nn.enhanced()
}

/// Commit the preference and the affected keys together. Check the old
/// values again in SQLite, so a late edit or lock wins over a cached row.
fn switch_db(db: &crate::db::Db, changes: &[(i64, i32, i32)], prefs: Option<&str>) -> rusqlite::Result<Vec<(i64, i32)>> {
    let tx = db.conn.unchecked_transaction()?;
    let mut changed = Vec::with_capacity(changes.len());
    {
        let mut update = tx.prepare("UPDATE tracks SET key=?1 WHERE id=?2 AND key=?3 AND key_manual=0 AND grid_locked=0 AND key_text=''")?;
        for &(id, from, to) in changes {
            if update.execute(rusqlite::params![to, id, from])? == 1 {
                changed.push((id, to));
            }
        }
    }
    if let Some(prefs) = prefs {
        tx.execute("INSERT OR REPLACE INTO settings(key,value) VALUES('prefs',?1)", [prefs])?;
    }
    tx.commit()?;
    Ok(changed)
}

pub fn set_mode(app: &mut App, mode: u8) {
    if mode as usize >= MODES.len() || app.prefs.key_nn.mode == mode || !load(app) {
        return;
    }
    let swaps: Vec<_> = app
        .keynn
        .stored
        .iter()
        .filter_map(|(&id, s)| {
            let t = app.track(id)?;
            swap_target(t, s, mode).map(|to| (id, t.key, to))
        })
        .collect();
    let old = app.prefs.key_nn.mode;
    app.prefs.key_nn.mode = mode;
    // Like App::save_prefs, defer the preference write in a sub-browser.
    let prefs = if app.ext.in_sub {
        None
    } else {
        match serde_json::to_string(&app.prefs) {
            Ok(p) => Some(p),
            Err(e) => {
                app.prefs.key_nn.mode = old;
                app.toast_err(format!("Could not save key analysis preferences ({e})."));
                return;
            }
        }
    };
    let changed = match switch_db(&app.db, &swaps, prefs.as_deref()) {
        Ok(v) => v,
        Err(e) => {
            app.prefs.key_nn.mode = old;
            app.toast_err(format!("Could not switch the key detector ({e})."));
            return;
        }
    };
    if prefs.is_none() {
        app.save_prefs();
    }
    for &(id, to) in &changed {
        if let Some(t) = app.track_mut(id) {
            t.set_key(to);
        }
    }
    if !changed.is_empty() {
        app.list_dirty = true;
        app.toast(format!("Updated {} track keys using {}.", changed.len(), MODES[mode as usize]));
    }
    app.keynn.error = None;
    if mode == 0 {
        app.keynn.cancel.store(true, Ordering::Relaxed);
        app.keynn.rx = None;
        app.keynn.downloading = None;
    } else {
        app.keynn.ready = crate::key_nn::model_ready();
        if !app.keynn.ready && app.screenshot.is_none() {
            start_download(app);
        }
    }
}

/// The key a track gets when the detector is switched to `mode`, if any: only a key the last
/// analysis set and that nobody changed since (not chosen by the user, not imported, not
/// locked) is swapped.
pub fn swap_target(t: &Track, s: &Stored, mode: u8) -> Option<i32> {
    let to = match mode {
        0 => s.rb_key,
        1 => s.nn_key,
        2 => s.pitch?.0,
        _ => return None,
    };
    let from = t.key;
    ((0..24).contains(&from)
        && (0..24).contains(&to)
        && s.applied
        && !t.key_manual
        && !t.grid_locked
        && t.key_text.is_empty()
        && (from == s.rb_key || from == s.nn_key || s.pitch.is_some_and(|(k, _)| k == from))
        && from != to)
        .then_some(to)
}

fn start_download(app: &mut App) {
    if app.keynn.rx.is_some() {
        return;
    }
    let (tx, rx) = crossbeam_channel::unbounded();
    app.keynn.rx = Some(rx);
    app.keynn.downloading = Some((0, crate::key_nn::MODEL.size));
    app.keynn.error = None;
    // A cancelled download can still be returning from a read. Each
    // attempt owns its token and its temporary file.
    app.keynn.cancel = Arc::new(AtomicBool::new(false));
    let cancel = app.keynn.cancel.clone();
    let ctx = app.ctx.clone();
    std::thread::spawn(move || {
        let mut last = std::time::Instant::now();
        let r = crate::key_nn::download(
            &mut |d, t| {
                if last.elapsed().as_millis() > 150 {
                    let _ = tx.send(Msg::Progress(d, t));
                    ctx.request_repaint();
                    last = std::time::Instant::now();
                }
            },
            &cancel,
        );
        let _ = tx.send(Msg::Done(r.map_err(|e| format!("{e:#}"))));
        ctx.request_repaint();
    });
}

/// Every frame: load the stored keys once, follow the download.
pub fn poll(app: &mut App) {
    if !app.keynn.started {
        app.keynn.started = true;
        if !app.keynn.loaded {
            load(app);
        }
        // Screenshot switch: PREPDECK_SHOT_KEYNN=1 shows the Enhanced choice.
        if app.screenshot.is_some() && std::env::var("PREPDECK_SHOT_KEYNN").is_ok() {
            app.prefs.key_nn.mode = 1;
        }
        // Chosen before and the model is gone (or never arrived): fetch it again.
        if app.prefs.key_nn.enhanced() {
            app.keynn.ready = crate::key_nn::model_ready();
            if !app.keynn.ready && app.screenshot.is_none() {
                start_download(app);
            }
        }
    }
    let Some(rx) = &app.keynn.rx else { return };
    let r = loop {
        match rx.try_recv() {
            Ok(Msg::Progress(d, t)) => app.keynn.downloading = Some((d, t)),
            Ok(Msg::Done(r)) => break r,
            Err(crossbeam_channel::TryRecvError::Empty) => return,
            Err(crossbeam_channel::TryRecvError::Disconnected) => break Err("download worker stopped".into()),
        }
    };
    app.keynn.rx = None;
    app.keynn.downloading = None;
    match r {
        Ok(()) => {
            app.keynn.ready = true;
            app.toast("Enhanced key analysis is ready. Use Track > Analyze Key for existing tracks.");
        }
        Err(e) => {
            let msg = format!("The Enhanced key model could not be downloaded ({e}). Key analysis stays rekordbox-compatible.");
            // Back to rekordbox-compatible, keys swapped back where they had been swapped.
            set_mode(app, 0);
            app.keynn.error = Some(msg.clone());
            app.toast_err(msg);
        }
    }
}

/// Preferences > Analysis > Key Analysis: the detector row and its status line.
pub fn prefs_rows(app: &mut App, ui: &mut Ui) {
    kit::separator(ui);
    let cur = if app.prefs.key_nn.enhanced() { app.prefs.key_nn.mode as usize } else { 0 };
    let mut pick = None;
    kit::labeled(ui, "Key analysis", |ui| {
        kit::combo("keynn_mode", 250.0, MODES[cur], 14.0).show_ui(ui, |ui| {
            for (i, m) in MODES.iter().enumerate() {
                if ui.selectable_label(cur == i, *m).clicked() {
                    pick = Some(i as u8);
                }
            }
        });
        kit::help(ui, 12.0, TIP);
    });
    if let Some(m) = pick {
        set_mode(app, m);
    }
    let m = &crate::key_nn::MODEL;
    let status = if let Some((d, t)) = app.keynn.downloading {
        Some((format!("Downloading {} ({:.0}%)", m.name, d as f64 / t.max(1) as f64 * 100.0), DIM))
    } else if let Some(e) = &app.keynn.error {
        Some((e.clone(), CAUTION))
    } else if app.prefs.key_nn.enhanced() && app.keynn.ready {
        let checked = app.prefs.key_nn.pitch_check();
        let n = if checked { app.keynn.stored.values().filter(|s| s.pitch.is_some()).count() } else { app.keynn.stored.len() };
        let noun = if n == 1 { "track" } else { "tracks" };
        let message = if checked {
            format!("{n} {noun} checked at 12 pitches. Use Track > Analyze Key to check selected tracks.")
        } else {
            format!("{} ({} licence) is ready. {n} {noun} analysed.", m.name, m.licence)
        };
        Some((message, DIM))
    } else if app.prefs.key_nn.enhanced() {
        Some((
            format!("{} is unavailable. Keys stay rekordbox-compatible until the model is ready.", m.name),
            DIM,
        ))
    } else {
        None
    };
    if let Some((s, col)) = status {
        let r = kit::block(ui, |ui| {
            ui.add(egui::Label::new(kit::text(s, 11.0).color(col.c())).wrap().sense(Sense::hover()))
        });
        // Where the model comes from and its licence, on hover (as for the stem models).
        r.on_hover_text(format!(
            "{} from {} ({} licence). The app verifies the model checksum before use.",
            m.name, m.source, m.licence
        ));
    }
}

/// Hover text of a track's Key cell when its key is the Enhanced one: the confidence and the
/// rekordbox-compatible key.
pub fn key_tip(app: &App, t: &Track) -> Option<String> {
    if !app.prefs.key_nn.enhanced() || t.key_manual || !t.key_text.is_empty() {
        return None;
    }
    let s = app.keynn.stored.get(&t.id)?;
    if !s.applied {
        return None;
    }
    let (detector, score) = match s.pitch {
        Some((k, conf)) if app.prefs.key_nn.pitch_check() && t.key == k => ("Enhanced · 12 pitches", conf),
        _ if t.key == s.nn_key => ("Enhanced · single pass", s.conf),
        _ => return None,
    };
    let compatible = key_name(s.rb_key, app.prefs.key_alnum);
    let detail = if compatible.is_empty() {
        "The compatible detector could not estimate a key.".to_string()
    } else {
        format!("The compatible detector found {compatible}.")
    };
    Some(format!("{detector} · strength {:.0}%. {detail}", score * 100.0))
}

/// The Key cell's hover text (track list), when there is one; nothing is drawn.
pub fn key_cell_tip(app: &App, ui: &mut Ui, t: &Track, r: Rect) {
    if !ui.rect_contains_pointer(r) {
        return;
    }
    if let Some(tip) = key_tip(app, t) {
        let _ = ui.interact(r, ui.id().with(("keynn_tip", t.id)), Sense::hover()).on_hover_text(tip);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::key_nn::NnKey;

    #[test]
    fn chosen_key_follows_the_preference() {
        let nn = Some(NnKey { key: 7, conf: 0.9, pitch: Some((14, 0.65)) });
        assert_eq!(chosen_key(&KeyNnPrefs { mode: 2 }, 3, nn), 14);
        assert_eq!(chosen_key(&KeyNnPrefs { mode: 0 }, 3, nn), 3);
        assert_eq!(chosen_key(&KeyNnPrefs { mode: 1 }, 3, nn), 7);
        assert_eq!(
            chosen_key(&KeyNnPrefs { mode: 1 }, 3, None),
            3,
            "no network result: the rekordbox-compatible key"
        );
        assert_eq!(chosen_key(&KeyNnPrefs::default(), 3, nn), 3, "rekordbox-compatible is the default");
    }

    #[test]
    fn pitch_check_round_trip_and_older_pairs_are_independent() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("pitch.db");
        let db = crate::db::Db::open(&path).unwrap();
        let track = Track { path: "test.wav".into(), key: 3, ..Default::default() };
        let id = db.insert_track(&track).unwrap();
        let ordinary = Stored { rb_key: 3, nn_key: 7, conf: 0.8, pitch: None, applied: true };
        store_keys(&db, id, ordinary).unwrap();
        assert_eq!(read_keys(&db).unwrap()[&id], ordinary);
        assert_eq!(swap_target(&track, &ordinary, 2), None);
        let triple = Stored { pitch: Some((14, 0.73)), ..ordinary };
        store_keys(&db, id, triple).unwrap();
        drop(db);
        let db = crate::db::Db::open(&path).unwrap();
        let after = read_keys(&db).unwrap()[&id];
        assert_eq!(triple, after);
        for from in [3, 7, 14] {
            for (mode, to) in [(0, 3), (1, 7), (2, 14)] {
                let t = Track { key: from, ..track.clone() };
                assert_eq!(swap_target(&t, &after, mode), (from != to).then_some(to));
                assert_eq!(swap_target(&Track { grid_locked: true, ..t.clone() }, &after, mode), None);
                assert_eq!(swap_target(&Track { key_manual: true, ..t.clone() }, &after, mode), None);
                assert_eq!(swap_target(&Track { key_text: "8A".into(), ..t }, &after, mode), None);
            }
        }
        store_keys(&db, id, ordinary).unwrap();
        assert_eq!(read_keys(&db).unwrap()[&id], ordinary);
        store_keys(&db, id, triple).unwrap();
        db.conn.execute("DELETE FROM key_nn WHERE track_id=?1", [id]).unwrap();
        let left: i32 = db.conn.query_row("SELECT count(*) FROM key_nn_pitch", [], |r| r.get(0)).unwrap();
        assert_eq!(left, 0);
    }

    #[test]
    fn switching_swaps_only_keys_analysis_set() {
        let s = Stored {
            rb_key: 3,
            nn_key: 7,
            pitch: None,
            conf: 0.8,
            applied: true,
        };
        let mut t = Track {
            key: 3,
            ..Default::default()
        };
        assert_eq!(swap_target(&t, &s, 1), Some(7));
        t.key = 7;
        assert_eq!(swap_target(&t, &s, 0), Some(3));
        assert_eq!(swap_target(&t, &s, 1), None, "already the Enhanced key");
        t.key = 5;
        assert_eq!(swap_target(&t, &s, 0), None, "changed since the analysis");
        t.key = 7;
        t.key_manual = true;
        assert_eq!(swap_target(&t, &s, 0), None, "chosen by the user");
        t.key_manual = false;
        t.key_text = "Fm".into();
        assert_eq!(swap_target(&t, &s, 0), None, "imported spelling");
        t.key_text.clear();
        t.grid_locked = true;
        assert_eq!(swap_target(&t, &s, 0), None, "locked");
        t.grid_locked = false;
        assert_eq!(swap_target(&t, &Stored { applied: false, ..s }, 0), None, "a kept tag key");
        assert_eq!(
            swap_target(&t, &Stored { rb_key: -1, ..s }, 0),
            None,
            "a missing estimate must not erase a key"
        );
        t.key = s.rb_key;
        assert_eq!(swap_target(&t, &Stored { nn_key: 24, ..s }, 1), None, "an invalid estimate is ignored");
    }

    #[test]
    fn prefs_default_and_old_settings() {
        let p: KeyNnPrefs = serde_json::from_str("{}").unwrap();
        assert_eq!(p, KeyNnPrefs { mode: 0 });
    }

    #[test]
    fn switching_rechecks_locks_and_never_overwrites_late_edits() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("pairs.db");
        let db = crate::db::Db::open(&path).unwrap();
        let mut ids = vec![];
        let pair = Stored {
            rb_key: 3,
            nn_key: 7,
            pitch: None,
            conf: 0.8,
            applied: true,
        };
        assert!(read_keys(&db).unwrap().is_empty());
        for n in 0..5 {
            let id = db
                .insert_track(&Track {
                    path: format!("test-{n}.wav"),
                    key: 3,
                    ..Default::default()
                })
                .unwrap();
            store_keys(&db, id, pair).unwrap();
            ids.push(id);
        }
        drop(db);
        let db = crate::db::Db::open(&path).unwrap();
        assert_eq!(read_keys(&db).unwrap().len(), 5);
        assert_eq!(read_keys(&db).unwrap()[&ids[0]], pair);
        db.conn.execute("UPDATE tracks SET key_manual=1 WHERE id=?1", [ids[1]]).unwrap();
        db.conn.execute("UPDATE tracks SET grid_locked=1 WHERE id=?1", [ids[2]]).unwrap();
        db.conn.execute("UPDATE tracks SET key_text='D' WHERE id=?1", [ids[3]]).unwrap();
        db.conn.execute("UPDATE tracks SET key=9 WHERE id=?1", [ids[4]]).unwrap();
        let changes = ids.iter().map(|&id| (id, 3, 7)).collect::<Vec<_>>();
        assert_eq!(switch_db(&db, &changes, Some("enhanced")).unwrap(), vec![(ids[0], 7)]);
        assert_eq!(db.setting("prefs").as_deref(), Some("enhanced"));
        let keys = || db.all_tracks().unwrap().into_iter().map(|t| (t.id, t.key)).collect::<HashMap<_, _>>();
        let saved = keys();
        assert_eq!(ids.iter().map(|id| saved[id]).collect::<Vec<_>>(), [7, 3, 3, 3, 9]);
        assert_eq!(switch_db(&db, &[(ids[0], 7, 3)], Some("compatible")).unwrap(), vec![(ids[0], 3)]);
        assert_eq!(keys()[&ids[0]], 3);
        db.conn.execute("DELETE FROM tracks WHERE id=?1", [ids[0]]).unwrap();
        assert!(!read_keys(&db).unwrap().contains_key(&ids[0]));
    }

    #[test]
    fn failed_preference_save_rolls_back_key_changes() {
        let dir = tempfile::tempdir().unwrap();
        let db = crate::db::Db::open(&dir.path().join("rollback.db")).unwrap();
        let id = db
            .insert_track(&Track {
                path: "a.wav".into(),
                key: 3,
                ..Default::default()
            })
            .unwrap();
        db.conn
            .execute_batch("CREATE TRIGGER stop_pref BEFORE INSERT ON settings BEGIN SELECT RAISE(ABORT,'test'); END;")
            .unwrap();
        assert!(switch_db(&db, &[(id, 3, 7)], Some("enhanced")).is_err());
        assert_eq!(db.all_tracks().unwrap()[0].key, 3);
    }
}
