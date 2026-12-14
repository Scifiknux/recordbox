//! A waveform drop carries the range it picked up. A capture requested by pressing
//! a slot takes the range at that press. Neither follows the playhead afterwards.
use super::*;
use std::sync::Weak;
use std::time::{Duration, Instant};

pub(crate) struct Capture {
    src: u8,
    track: i64,
    audio: Weak<Decoded>,
    pub start: f64,
    pub end: f64,
    bpm: f64,
    first: f64,
    from_stem: bool,
}

pub(super) struct CaptureWait {
    target: (usize, usize),
    clip: Capture,
    live: Arc<crate::stems::Live>,
    since: Instant,
}

impl Capture {
    fn same_source(&self, track: Option<i64>, audio: &Arc<Decoded>) -> bool {
        track == Some(self.track) && self.audio.as_ptr() == Arc::as_ptr(audio)
    }

    fn frames(&self, sr: u32) -> (usize, usize) {
        let start = (self.start * sr as f64).round() as usize;
        (start, start + capture_frames(self.start, self.end, sr))
    }
}

impl App {
    /// The DRUM CAPTURE rectangle and the clip have the same source and beat range.
    pub(crate) fn groove_selection(&self, src: u8) -> Option<Capture> {
        if src >= self.deck_count() || !self.groove_visible() || crate::app_hooks::mpl_shown(self) {
            return None;
        }
        let d = self.deck_of(src);
        let track = d.track?;
        let (pos, duration, audio) = {
            let s = self.player.decks[src as usize].lock();
            let a = s.audio.as_ref()?;
            (
                s.pos / a.sr.max(1) as f64,
                d.duration.min(a.duration()),
                Arc::downgrade(a),
            )
        };
        if !(0.0..duration).contains(&pos) {
            return None;
        }
        let (start, end, bpm, first) =
            capture_range(&d.beats, pos, self.gc.capture_len as usize, duration);
        Some(Capture {
            src,
            track,
            audio,
            start,
            end,
            bpm,
            first,
            from_stem: self.prefs.groove.capture_stem != 2,
        })
    }

    /// Pressing a slot takes the next 4 / 8 / 16 / 32 beats from the armed deck.
    pub fn groove_capture(&mut self, view_deck: usize, idx: usize) -> bool {
        let Some(clip) = self
            .gc
            .capture_on
            .and_then(|src| self.groove_selection(src))
        else {
            return false;
        };
        self.capture_clip(view_deck, idx, clip)
    }

    pub(super) fn cancel_capture_target(&mut self, deck: usize, idx: usize) {
        self.gc.capture_wait.retain(|w| w.target != (deck, idx));
    }

    pub(super) fn poll_captures(&mut self, visible: bool) {
        if self.gc.capture_wait.is_empty() {
            return;
        }
        if !visible || crate::app_hooks::mpl_shown(self) {
            self.gc.capture_wait.clear();
            return;
        }
        let count = self.deck_count();
        for w in std::mem::take(&mut self.gc.capture_wait) {
            let (deck, idx) = w.target;
            if deck >= count as usize || w.clip.src >= count {
                continue;
            }
            let d = self.deck_of(w.clip.src);
            let Some(audio) = &d.audio else { continue };
            if !w.clip.same_source(d.track, audio) {
                continue;
            }
            let still = {
                let s = self.player.decks[w.clip.src as usize].lock();
                s.stems_ready
                    .as_ref()
                    .is_some_and(|r| Arc::ptr_eq(r, &w.live))
                    || (w.live.complete()
                        && s.stems
                            .as_ref()
                            .is_some_and(|r| Arc::ptr_eq(r, &w.live.stems())))
            };
            if !still {
                continue;
            }
            let (a, b) = w.clip.frames(crate::stems::htdemucs::SAMPLE_RATE);
            if w.live.ready_span(a, b.saturating_sub(1).max(a)) {
                self.capture_clip(deck, idx, w.clip);
            } else if w.since.elapsed() > Duration::from_secs(180) {
                self.toast_err("Invalid operation. The STEMS function analysis is not complete.");
            } else {
                self.gc.capture_wait.push(w);
                self.ctx.request_repaint_after(Duration::from_millis(30));
            }
        }
    }

    pub(crate) fn capture_clip(&mut self, view_deck: usize, idx: usize, clip: Capture) -> bool {
        let src = clip.src;
        if src >= self.deck_count()
            || view_deck >= self.deck_count() as usize
            || idx >= SLOTS
            || !self.groove_visible()
            || crate::app_hooks::mpl_shown(self)
        {
            return false;
        }
        let (audio, stems, live) = {
            let s = self.player.decks[src as usize].lock();
            (s.audio.clone(), s.stems.clone(), s.stems_ready.clone())
        };
        let Some(audio) = audio else { return false };
        if !clip.same_source(self.deck_of(src).track, &audio)
            || self.groove_locked(view_deck, idx, false)
        {
            return false;
        }
        let Some(track) = self.track(clip.track).cloned() else {
            return false;
        };
        let (a, b, bpm, first, from_stem) =
            (clip.start, clip.end, clip.bpm, clip.first, clip.from_stem);
        if from_stem && stems.is_none() {
            self.toast_err("Invalid operation. The STEMS function analysis is not complete.");
            return false;
        }
        self.cancel_capture_target(view_deck, idx);
        if let Some(live) = live.filter(|l| from_stem && !l.complete()) {
            let (f0, f1) = clip.frames(crate::stems::htdemucs::SAMPLE_RATE);
            if !live.ready_span(f0, f1.saturating_sub(1).max(f0)) {
                live.request(f0, f1);
                self.gc.capture_wait.push(CaptureWait {
                    target: (view_deck, idx),
                    clip,
                    live,
                    since: Instant::now(),
                });
                return true;
            }
        }
        // The DRUMS part is kept at 44.1 kHz; the whole track at its own rate.
        let (sr, samples): (u32, Vec<f32>) = match stems.filter(|_| from_stem) {
            Some(st) => {
                let sr = crate::stems::htdemucs::SAMPLE_RATE;
                let f0 = ((a * sr as f64).round() as usize).min(st.len);
                let f1 = (f0 + capture_frames(a, b, sr)).min(st.len);
                (
                    sr,
                    (f0..f1)
                        .flat_map(|i| [st.data[i], st.data[st.len + i]])
                        .collect(),
                )
            }
            None => {
                let frames = audio.frames();
                let f0 = ((a * audio.sr as f64).round() as usize).min(frames);
                let f1 = (f0 + capture_frames(a, b, audio.sr)).min(frames);
                (audio.sr, audio.samples[f0 * 2..f1 * 2].to_vec())
            }
        };
        if samples.len() < 4 {
            return false;
        }
        let dir = crate::sampler_ext::capture_dir(&self.prefs.groove.capture_dir);
        let Ok(path) = crate::sampler_ext::write_capture(
            &dir,
            &track.display_title(),
            if from_stem {
                "_drum_capture"
            } else {
                "_capture"
            },
            sr,
            &samples,
        ) else {
            self.toast_err("Error while saving");
            return false;
        };
        if std::env::var_os("PREPDECK_SHOT_PLAYER").is_some() {
            eprintln!(
                "gctest: saved slot {idx} range {a:.9}..{b:.9} rate {sr} frames {}",
                samples.len() / 2
            );
        }
        // Loaded from what was written (16 bit), without reading the file back.
        let q: Vec<f32> = samples
            .iter()
            .map(|s| (s.clamp(-1.0, 1.0) * 32767.0).round() / 32768.0)
            .collect();
        let frames = q.len() / 2;
        let decoded = Arc::new(Decoded {
            sr,
            samples: q,
            raw_frames: frames,
            damaged: 0,
            truncated: false,
        });
        let name = path
            .file_stem()
            .map(|s| s.to_string_lossy().to_string())
            .unwrap_or_default();
        let info = SlotInfo {
            id: 0,
            name,
            url: path.to_string_lossy().to_string(),
            length: frames as i64,
            samplingrate: sr,
            gain: 50.0,
            bpm: bpm as f32,
            first_beat: first.max(0.0) as f32,
        };
        self.gc
            .loading
            .retain(|(d, i, _)| !(*d == view_deck && *i == idx));
        self.groove_set_decoded(view_deck, idx, &info, decoded);
        *self.groove_slot_mut(view_deck, idx) = Some(info);
        self.groove_save();
        // (rekordbox switches the flag of the panel's own deck off after a capture.)
        if self.gc.capture_on == Some(view_deck as u8) {
            self.gc.capture_on = None;
        }
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn audio() -> Arc<Decoded> {
        Arc::new(Decoded {
            sr: 48000,
            samples: vec![0.0; 8],
            raw_frames: 4,
            damaged: 0,
            truncated: false,
        })
    }

    #[test]
    fn a_late_capture_cannot_read_a_reloaded_or_different_track() {
        let original = audio();
        let clip = Capture {
            src: 0,
            track: 42,
            audio: Arc::downgrade(&original),
            start: 1.75,
            end: 3.625,
            bpm: 128.0,
            first: 0.25,
            from_stem: true,
        };
        assert_eq!(clip.frames(48000), (84000, 174000));
        assert_eq!(clip.frames(44100), (77175, 159863));
        assert!(clip.same_source(Some(42), &Arc::clone(&original)));
        assert!(!clip.same_source(Some(18), &original));
        assert!(!clip.same_source(None, &original));
        let replacement = audio();
        assert!(!clip.same_source(Some(42), &replacement));
        drop(original);
        assert!(!clip.same_source(Some(42), &replacement));
        assert!(clip.audio.upgrade().is_none());
    }
}
