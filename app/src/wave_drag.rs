//! Dragging an enlarged waveform with the pointer (the horizontal one in `ui_player.rs`, the
//! vertical one in `ui_perf_layouts.rs`).
//!
//! A paused deck is moved by seeking, exactly under the pointer. A playing deck in Export or
//! Performance is held like a touched platter and follows the pointer as a scratch (the platter's own
//! path in the engine, `jog_touch` / `jog_speed`): before, the deck kept playing forward while
//! every frame seeked it back under the pointer, which made the waveform jitter and the sound
//! stutter. While the drag lasts the waveform is drawn at the pointer's position
//! (`ui_feel::hold_pos`), not at the audio's, so the picture follows the hand exactly.

use crate::app::App;

/// A drag was recognised on the waveform body. The deck kept playing while
/// egui distinguished a drag from a click. Don't replay all that pointer
/// travel as one fast scratch. Keep the full displacement for a paused deck.
pub fn start(app: &mut App, down: f32, pos: f64, now: f32, delta: f32) {
    if scratching(app) {
        app.deck.x.dk.wave_held = true;
        app.jog_touch(true);
        let current = app.pos();
        app.deck.drag_origin = Some((scratch_origin(down, now, delta), current));
        crate::ui_feel::hold_pos(app, current);
    } else {
        app.deck.drag_origin = Some((down, pos));
    }
}

pub(crate) fn scratch_origin(down: f32, now: f32, delta: f32) -> f32 {
    let previous = (now - delta).clamp(down.min(now), down.max(now));
    // A flick can cross the threshold in one event. Otherwise the hand
    // took hold between samples. Keep the last quarter of the threshold
    // interval for position and its full movement for the speed estimate.
    // Two pointer updates can arrive before the first audio block.
    if previous == down {
        down
    } else {
        now - (now - previous) * 0.25
    }
}

fn scratching(app: &App) -> bool {
    // UiPlayer::eventWaveView sends touchJog and setJogSpeed in both modes.
    app.playing() && app.deck.audio.is_some()
}

/// The pointer is at track time `t` (seconds): move the deck there. `dt`: the frame's length.
/// Returns how far the target moved since the last call (for the waveform link).
pub fn to(app: &mut App, t: f64, hand_step: f64, dt: f64) -> f64 {
    let t = t.clamp(0.0, app.deck.duration.max(0.0));
    let before = crate::ui_feel::held_pos(app).unwrap_or_else(|| app.pos());
    crate::ui_feel::hold_pos(app, t);
    if app.deck.x.dk.wave_held {
        let step = if hand_step * (t - before) > 0. { hand_step } else { t - before };
        app.jog_wave(step, t, dt);
    } else {
        app.seek(t);
    }
    t - before
}

/// Update speed and distance from a single audio position, under the deck lock.
pub(crate) fn move_record(s: &mut crate::audio::PlayState, step: f64, t: f64, dt: f64) {
    let Some(audio) = &s.audio else { return };
    let sr = f64::from(audio.sr);
    // The screen and the audio device have independent clocks. Keep
    // estimating the display interval even after reaching the end of a
    // movement in the audio thread. Otherwise a long then a short frame
    // can give a constant pointer drag two very different speeds.
    let dt = dt.clamp(1.0 / 500.0, 1.0 / 20.0);
    let first = !s.dk.wave_left.is_finite() || s.dk.wave_dt <= 0.;
    // A missed refresh is often followed by two close reports. Limit
    // the influence of any one interval rather than interpreting that
    // pair as a sudden braking and acceleration of the hand. A real
    // change of direction or pointer displacement still applies at once.
    let dt = if first {
        dt
    } else {
        let prev = s.dk.wave_dt;
        0.6 * dt.clamp(0.75 * prev, 1.25 * prev) + 0.4 * prev
    };
    s.dk.wave_dt = dt;
    let behind = t - step - s.pos / sr;
    // One part of the first step is accounted for by the new position.
    // The other three parts let the sound follow the hand between calls.
    let lead = (0.75 * step).clamp(-0.016, 0.016);
    let mut v = if step == 0. {
        // Once the hand stops, finish the remaining fraction of the
        // movement across a buffer. Do not leave the sound a few ms
        // away from the displayed cue through the rest of the hold.
        if behind.abs() * sr < 0.5 { 0. } else { (behind / dt).clamp(-2., 2.) }
    } else {
        let correction = if first { 0. } else { (0.5 * behind + lead / 3.) / dt };
        // WidgetWaveView::mouseDrag clamps the platter speed in both directions.
        (step / dt + correction.clamp(-2.0, 2.0)).clamp(-16.0, 16.0)
    };
    if let crate::deck::Jog::Speed(last) = s.dk.jog {
        if !first && last * step > 0. && v * step > 0. {
            v = 0.6 * v + 0.4 * last;
        }
    }
    s.dk.jog = crate::deck::Jog::Speed(v);
    // Stop within a fraction of a step (at most 16 ms) even if the UI
    // stalls. A still pointer has no such allowance.
    s.dk.wave_left = (t + lead) * sr - s.pos;
}

/// The button was let go.
pub fn end(app: &mut App) {
    let at = crate::ui_feel::held_pos(app);
    crate::ui_feel::release_pos(app);
    if app.deck.x.dk.wave_held {
        app.deck.x.dk.wave_held = false;
        app.jog_touch(false);
        // Land exactly where the pointer left it.
        if let Some(t) = at.filter(|t| (t - app.pos()).abs() > 0.004) {
            app.seek(t);
        }
    }
}

/// How much more of the track an enlarged waveform shows at the deck's tempo: rekordbox scales
/// the waveform by current BPM / original BPM, so two decks playing at the same BPM have their
/// beats the same distance apart and scroll at the same speed, whatever their tracks' own
/// tempos (`djplay::WidgetWaveView::updateBpmWaveScale` 0x102110ebc: the ratio of
/// `DjEngineIF::getLowerBpm(deck, 1)` to `getLowerBpm(deck, 0)`, not below 0.1, and 1.0 for a
/// track without a BPM; passed to `setWaveScaleRatio`). rekordbox applies it 100 ms after a
/// tempo change (`operateWaveViewUpdateBpmScaleWithWait`); here it follows at once.
pub fn tempo_scale(app: &App) -> f64 {
    scale_for(app.current_bpm(), app.deck_speed())
}

fn scale_for(bpm: f64, speed: f64) -> f64 {
    let now = bpm * speed;
    if bpm * now == 0.0 {
        return if bpm > 1.19e-7 { 0.1 } else { 1.0 };
    }
    (now / bpm).max(0.1)
}

#[cfg(test)]
mod tests {
    use super::{scale_for, scratch_origin};

    #[test]
    fn playing_scratch_uses_the_end_of_the_step_without_shortening_a_flick() {
        for d in [-1., 1.] {
            let now = 100. + 9. * d;
            assert_eq!(now - scratch_origin(100., now, 3. * d), 0.75 * d);
            // A single fast movement can cover the whole distance. A move
            // into the widget before the press must never count towards it.
            assert_eq!(scratch_origin(100., now, 9. * d), 100.);
            assert_eq!(scratch_origin(100., now, 19. * d), 100.);
            assert_eq!(scratch_origin(100., now, 0.), now);
        }
    }

    #[test]
    fn two_decks_at_the_same_bpm_have_the_same_beat_spacing() {
        // 131 BPM as it is, and 105.39 BPM sped up to 131: the beats are as far apart in
        // pixels (seconds per beat / seconds across the waveform).
        let across = 4.0;
        let a = (60.0 / 131.0) / (across * scale_for(131.0, 1.0));
        let b = (60.0 / 105.39) / (across * scale_for(105.39, 131.0 / 105.39));
        assert!((a - b).abs() < 1e-12, "{a} {b}");
        // rekordbox's limits: never below a tenth, and no scaling without a BPM.
        assert_eq!(scale_for(120.0, 0.0), 0.1);
        assert_eq!(scale_for(120.0, 0.05), 0.1);
        assert_eq!(scale_for(0.0, 1.3), 1.0);
        assert_eq!(scale_for(120.0, 1.0), 1.0);
    }
}
