//! Waveform rendering shared by the horizontal, vertical and edit views.

use crate::analysis::rb_wave::zoom;
use crate::app::Deck;
use crate::model::{BandWave, Waveform, WAVE_FPS};
use crate::theme::*;
mod lane;
mod overview;
pub(crate) mod preview;
use eframe::egui::Color32;
pub(crate) use lane::Lane;
pub(crate) use overview::overview;

type Layers = [(f32, Color32); 3];
const BLANK: (f32, Color32) = (0., Color32::TRANSPARENT);

/// The downbeat has a white stroke and a black stroke of equal width
/// immediately after it, even across the brightest part of the wave.
pub(crate) fn downbeat(p: &eframe::egui::Painter, white: eframe::egui::Rect, vertical: bool) {
    use eframe::egui::vec2;
    let offset = if vertical { vec2(0., white.height()) } else { vec2(white.width(), 0.) };
    p.rect_filled(white, 0., Color32::WHITE);
    p.rect_filled(white.translate(offset), 0., Color32::BLACK);
}

// Approximate the reduced Export palette for cached 150 Hz files
// while the player's full list of vertices is still being built.
fn display([r, g, b]: [u8; 3]) -> Color32 {
    match [r, g, b] {
        [0, 85, 225] => Color32::from_rgb(0, 78, 224),
        [255, 166, 0] => WAVE_MID,
        [180, 105, 10] => Color32::from_rgb(177, 98, 0),
        [255, 240, 215] => Color32::from_rgb(254, 241, 213),
        [245, 235, 215] => WAVE_HIGH,
        _ => Color32::from_rgb(r, g, b),
    }
}

pub(crate) struct Detail<'a> {
    wave: &'a Waveform,
    mode: u8,
    bands: Option<&'a BandWave>,
    zoom: Option<&'a zoom::Zoom>,
}

impl<'a> Detail<'a> {
    pub(crate) fn new(wave: &'a Waveform, mode: u8, deck: Option<&'a Deck>) -> Self {
        let measured = wave.measured.as_deref();
        let bands = deck
            .and_then(|d| d.rb_wave.as_ref())
            .or_else(|| measured.map(|w| &w.bands));
        let zoom = deck.and_then(|d| d.zoom.get());
        Self {
            wave,
            mode,
            bands,
            zoom,
        }
    }

    /// Heights in points, across the full waveform or for a single half.
    pub(crate) fn at(&mut self, t0: f64, t1: f64, full: f32, half: bool) -> Option<Layers> {
        if t1 <= 0. || self.wave.frames.is_empty() {
            return None;
        }
        let start = t0.max(0.);
        if self.mode >= 2 {
            let bands = if let Some(data) = self.bands.filter(|w| !w.0.is_empty()) {
                let a = (start * WAVE_FPS) as usize;
                if a >= data.0.len() {
                    return None;
                }
                let b = ((t1 * WAVE_FPS).ceil() as usize).clamp(a + 1, data.0.len());
                let mut peak = [0u8; 3];
                for v in &data.0[a..b] {
                    for k in 0..3 {
                        peak[k] = peak[k].max(v[k]);
                    }
                }
                peak.map(|v| v as f32 / 128.)
            } else {
                crate::export::anlz::three_band_detail(&self.linear(start, t1)?)
                    .map(|v| v as f32 / 128.)
            };
            return Some(zoom::layers(bands, full.max(1.), half).map(|(h, c)| (h, display(c))));
        }
        let v = Waveform::disp(&self.linear(start, t1)?);
        let (h, c) = crate::ui_player::wave_bars(self.mode, v)[0];
        Some([(h * full, c), BLANK, BLANK])
    }

    fn linear(&self, t0: f64, t1: f64) -> Option<[u8; 8]> {
        let data = &self.wave.frames;
        let a = (t0 * WAVE_FPS) as usize;
        if a >= data.len() {
            return None;
        }
        let b = ((t1 * WAVE_FPS).ceil() as usize).clamp(a + 1, data.len());
        let mut m = [0u8; 8];
        for f in &data[a..b] {
            for k in 0..8 {
                m[k] = m[k].max(f[k]);
            }
        }
        Some(m)
    }
}
