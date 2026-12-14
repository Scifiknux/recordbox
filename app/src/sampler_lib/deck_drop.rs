//! A drop belongs to the deck under the pointer, even if a different deck
//! is active by the time the tag reader finishes. Leave any folder or
//! playlist import running independently.
use crate::app::App;
use std::path::Path;

impl App {
    pub(crate) fn drop_sample_here(&mut self, path: &str) {
        if let Some(id) = self.db.track_by_path(path) {
            self.load_track_here(id);
            return;
        }
        if !self.performance()
            || !self.can_load_here()
            || crate::prefs_bridge::import_protected(self)
        {
            return;
        }
        let file = Path::new(path);
        if !file.is_file() || !crate::audio::has_audio_extension(file) {
            self.toast_err("The sample could not be opened.");
            return;
        }
        self.deck.sample_drop = Some(crate::jobs::spawn_import(
            vec![file.to_owned()],
            self.ctx.clone(),
        ));
    }

    pub(crate) fn poll_sample_drop(&mut self) {
        let Some(rx) = self.deck.sample_drop.take() else {
            return;
        };
        if !self.performance() || self.px.active >= self.deck_count() {
            return;
        }
        let t = match rx.try_recv() {
            Ok(Some(t)) => t,
            Err(crossbeam_channel::TryRecvError::Empty) => {
                self.deck.sample_drop = Some(rx);
                return;
            }
            _ => {
                self.toast_err("The sample could not be opened.");
                return;
            }
        };
        // A second deck or a parallel import may have added this sample in the meantime.
        if let Some(id) = self.db.track_by_path(&t.path) {
            self.load_track_here(id);
            return;
        }
        if !self.can_load_here() || crate::prefs_bridge::import_protected(self) {
            return;
        }
        if !Path::new(&t.path).is_file() {
            self.toast_err("The sample could not be opened.");
            return;
        }
        let id = match self.import_new_track(t) {
            Ok(id) => id,
            Err(e) => {
                self.toast_err(format!("The sample could not be imported: {e}"));
                return;
            }
        };
        // Append just this row. Reloading the collection stats every file on the UI thread.
        let Some(row) = self.db.track(id) else { return };
        self.index.insert(id, self.tracks.len());
        self.tracks.push(row);
        self.list_dirty = true;
        crate::ui_feel::tracks_touched();
        if self.prefs.auto_analysis {
            self.analyze(&[id], false);
        }
        self.load_track_here(id);
    }
}
