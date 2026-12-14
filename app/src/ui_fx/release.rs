//! RELEASE FX keeps its switch down until the last input lets go. In one-unit
//! mode both controllers feed the master, which has its own release and tempo.
use crate::{app::App, fx};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub(super) struct Selection {
    kind: u8,
    beats: [u8; 3],
}

impl Default for Selection {
    fn default() -> Self {
        Self {
            kind: 0,
            beats: fx::RELEASE.map(|r| r.1 as u8),
        }
    }
}

#[derive(Default)]
pub(crate) struct Control {
    selection: Selection,
    pointer: bool,
    // Track the source unit even when the two units share a master switch.
    shortcuts: [bool; 2],
    devices: Vec<(String, u8)>,
}

impl Control {
    pub(super) fn load(&mut self, kind: u8, beats: [u8; 3]) {
        self.selection = Selection {
            kind: kind.min((fx::RELEASE.len() - 1) as u8),
            beats: beats.map(|b| b.min((fx::RELEASE_BEATS.len() - 1) as u8)),
        };
        self.clear();
    }

    pub(super) fn saved(&self) -> Selection {
        self.selection.clone()
    }

    pub(super) fn restore(&mut self, selection: &Selection) {
        self.load(selection.kind, selection.beats);
    }

    pub fn kind(&self) -> u8 {
        self.selection.kind
    }

    pub(super) fn beats(&self) -> [u8; 3] {
        self.selection.beats
    }

    pub(super) fn index(&self) -> usize {
        self.selection.beats[self.kind() as usize] as usize
    }

    pub fn select(&mut self, kind: u8) {
        if !self.held() && (kind as usize) < fx::RELEASE.len() {
            self.selection.kind = kind;
        }
    }

    pub fn next(&mut self, direction: i32) {
        self.select(
            (self.kind() as i32 + direction.signum()).rem_euclid(fx::RELEASE.len() as i32) as u8,
        );
    }

    pub fn step(&mut self, direction: i32) {
        let i = self.kind() as usize;
        self.selection.beats[i] = (self.index() as i32 + direction.signum())
            .clamp(0, fx::RELEASE_BEATS.len() as i32 - 1) as u8;
    }

    pub fn shortcut(&mut self, unit: u8, down: bool) {
        self.shortcuts[unit as usize % 2] = down;
    }

    pub fn device(&mut self, name: &str, unit: u8, down: bool) {
        let current = self
            .devices
            .iter()
            .position(|(id, u)| id == name && *u == unit);
        match (current, down) {
            (None, true) => self.devices.push((name.to_owned(), unit)),
            (Some(i), false) => {
                self.devices.swap_remove(i);
            }
            _ => {}
        }
    }

    fn disconnect(&mut self, name: &str) {
        self.devices.retain(|(id, _)| id != name);
    }

    pub(super) fn pointer(&mut self, down: bool) {
        self.pointer = down;
    }

    pub fn held(&self) -> bool {
        self.pointer || self.shortcuts.contains(&true) || !self.devices.is_empty()
    }

    pub(super) fn clear(&mut self) {
        self.pointer = false;
        self.shortcuts = [false; 2];
        self.devices.clear();
    }

    pub(super) fn playing(&self) -> Option<(u8, f32)> {
        self.held()
            .then(|| (self.kind(), fx::RELEASE_BEATS[self.index()]))
    }
}

pub fn current(app: &App, unit: u8) -> &Control {
    if app.prefs.fx.effect.release_units == 1 {
        &app.px.fxx.master_release
    } else {
        &app.px.fx[unit as usize % 2].release
    }
}

pub fn current_mut(app: &mut App, unit: u8) -> &mut Control {
    if app.prefs.fx.effect.release_units == 1 {
        &mut app.px.fxx.master_release
    } else {
        &mut app.px.fx[unit as usize % 2].release
    }
}

pub fn disconnect(app: &mut App, name: &str) {
    for unit in &mut app.px.fx {
        unit.release.disconnect(name);
    }
    app.px.fxx.master_release.disconnect(name);
}

pub struct Tempo {
    pub auto: bool,
    tap: fx::Tap,
    pub tap_bpm: f32,
}

impl Default for Tempo {
    fn default() -> Self {
        Self {
            auto: true,
            tap: fx::Tap::new(),
            tap_bpm: 120.0,
        }
    }
}

impl Tempo {
    pub fn tap(&mut self, time: f64) {
        self.auto = false;
        if let Some(b) = self.tap.tap(time) {
            self.tap_bpm = b;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repaint_and_other_inputs_cannot_release_a_held_effect() {
        let mut r = Control::default();
        r.device("left", 0, true);
        r.pointer(false);
        assert_eq!(r.playing(), Some((0, 0.75)));
        r.shortcut(0, true);
        r.device("left", 0, false);
        assert!(r.held());
        r.pointer(true);
        r.shortcut(0, false);
        assert!(r.held());
        r.pointer(false);
        assert_eq!(r.playing(), None);
    }

    #[test]
    fn master_tracks_each_side_and_each_device_until_the_last_edge() {
        let mut r = Control::default();
        for _ in 0..10 {
            r.device("pair", 0, true);
        }
        r.device("pair", 1, true);
        r.device("another", 0, true);
        r.device("pair", 0, false);
        r.disconnect("another");
        assert!(r.held());
        r.next(1);
        assert_eq!(r.kind(), 0);
        r.device("pair", 1, false);
        assert!(!r.held());
        r.shortcut(0, true);
        r.shortcut(1, true);
        r.shortcut(0, false);
        assert!(r.held());
        r.clear();
        assert!(!r.held());
    }

    #[test]
    fn master_saves_its_own_beats_and_never_restores_a_press() {
        let mut r = Control::default();
        r.next(-1);
        r.step(1);
        r.pointer(true);
        assert_eq!(r.playing(), Some((2, 8.0)));
        let saved = r.saved();
        r.restore(&saved);
        assert!(!r.held());
        assert_eq!(r.kind(), 2);
        assert_eq!(r.index(), 8);
        r.load(250, [200; 3]);
        r.pointer(true);
        assert_eq!(r.playing(), Some((2, 16.0)));
    }
}
