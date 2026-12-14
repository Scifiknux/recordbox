//! Waveform rendering shared by the horizontal, vertical and edit views.

use crate::analysis::rb_wave::zoom;
use crate::app::Deck;
use crate::model::{BandWave, Waveform, WAVE_FPS};
use crate::theme::*;
use crate::ui_kit::Bars;
use eframe::egui::{Color32, Painter};

type Layers = [(f32, Color32); 3];
const BLANK: (f32, Color32) = (0., Color32::TRANSPARENT);

// Native vertex colours after the Metal display transform. Sampled
// in sRGB on the enlarged waveform in the Export reference.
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
    zoom: Option<zoom::Reader<'a>>,
}

impl<'a> Detail<'a> {
    pub(crate) fn new(wave: &'a Waveform, mode: u8, deck: Option<&'a Deck>) -> Self {
        let measured = wave.measured.as_deref();
        let bands = deck
            .and_then(|d| d.rb_wave.as_ref())
            .or_else(|| measured.map(|w| &w.bands));
        let zoom = deck
            .and_then(|d| d.zoom.get())
            .map(|z| z.reader(measured.map(|w| w.gain)));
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
            let bands = if let Some(zoom) = &mut self.zoom {
                let end = (t1 * 1000.).ceil() as usize;
                let first = ((start * 1000.).ceil() as usize).min(end.saturating_sub(1));
                zoom.column(first, end)
            } else if let Some(data) = self.bands.filter(|w| !w.0.is_empty()) {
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

fn treble(v: u8) -> f32 {
    (0.5 - 0.5 * ((v as i8 as f64 / 128.) * 3.14159265).cos()) as f32 * 128.
}

fn band_peak(cols: &[[u8; 3]]) -> f32 {
    cols.iter()
        .map(|&[l, m, h]| l as i8 as f32 + m as i8 as f32 + treble(h))
        .fold(1f32, f32::max)
        .min(128.)
}

// WidgetLoudView::create3BandsWholeImage. The overview uses a common
// peak for the three stacked bands. Its treble curve differs from the
// detail colour and needs to be applied before computing the peak.
fn stacked([l, m, h]: [u8; 3], peak: f32, height: f32) -> Layers {
    let lo = l as i8 as f32 * 1.2;
    let mid = lo + m as i8 as f32 * 0.6;
    let top = mid + treble(h) * 1.2;
    let scale = |v: f32| (v / peak * height).clamp(1., height);
    [
        (scale(top), Color32::WHITE),
        (scale(mid), Color32::from_rgb(255, 166, 0)),
        (scale(lo), WAVE_LOW),
    ]
}

pub(crate) fn overview(
    p: &Painter,
    deck: &Deck,
    w: &Waveform,
    mode: u8,
    x0: f32,
    width: f32,
    base: f32,
    height: f32,
    progress: f32,
) {
    let n = width.max(1.) as usize;
    let mut bars = Bars::new();
    let mut put = |i: usize, layer: Layers| {
        let x = x0 + i as f32 + 0.5;
        let played = i as f32 / (n as f32) < progress;
        for (h, c) in layer {
            bars.column(
                x,
                base,
                base - h,
                if played { c.gamma_multiply(0.45) } else { c },
            );
        }
    };
    let measured = deck
        .rb_wave
        .as_ref()
        .map(|b| b.1.as_slice())
        .filter(|b| !b.is_empty())
        .or_else(|| deck.zoom.get().map(|z| z.whole.as_slice()));
    if let Some(src) = measured.filter(|_| mode >= 2) {
        paint_bands(p, src, x0, width, base, height, progress);
        return;
    } else {
        let cols = w.columns(n);
        if mode >= 2 {
            let values: Vec<_> = cols
                .iter()
                .map(crate::export::anlz::three_band_overview)
                .collect();
            let peak = band_peak(&values);
            for (i, v) in values.into_iter().enumerate() {
                put(i, stacked(v, peak, height));
            }
        } else {
            let top = cols
                .iter()
                .map(|c| {
                    let d = Waveform::disp(c);
                    d[0].max(d[1])
                })
                .max()
                .unwrap_or(255)
                .max(1) as f32;
            let norm = (255. / top).min(4.);
            for (i, c) in cols.iter().enumerate() {
                let v = Waveform::disp(c).map(|v| (v as f32 * norm).min(255.) as u8);
                let (h, c) = crate::ui_player::wave_bars(mode, v)[0];
                put(i, [(h * height, c), BLANK, BLANK]);
            }
        }
    }
    bars.paint(p);
}

// WidgetLoudView prepares its overview as a 1200 by 25 image. Rasterise
// once on the original grid, including partial coverage of edge pixels.
// Scaling the bars themselves to the destination width drops narrow hits.
fn band_image(src: &[[u8; 3]]) -> eframe::egui::ColorImage {
    let w = src.len();
    let mut image = eframe::egui::ColorImage::new([w,25], Color32::TRANSPARENT);
    let peak = band_peak(src);
    for (x, &triple) in src.iter().enumerate() {
        for (h, col) in stacked(triple, peak, 24.) {
            for i in 0..h.ceil().min(24.) as usize {
                let cell = &mut image.pixels[(23 - i) * w + x];
                let mix = (h - i as f32).clamp(0., 1.);
                *cell = cell.lerp_to_gamma(col, mix);
            }
        }
    }
    image
}

fn paint_bands(
    p: &Painter,
    src: &[[u8; 3]],
    x0: f32,
    width: f32,
    base: f32,
    height: f32,
    progress: f32,
) {
    use eframe::egui::{pos2, Rect, TextureHandle, TextureOptions};
    use std::hash::{DefaultHasher, Hash, Hasher};
    thread_local! {
        static CACHE: std::cell::RefCell<Vec<(u64,TextureHandle)>>=Default::default();
    }
    let mut hash = DefaultHasher::new();
    src.hash(&mut hash);
    let key = hash.finish();
    let texture = CACHE.with(|cell| {
        let mut cache = cell.borrow_mut();
        if let Some((_, texture)) = cache.iter().find(|e| e.0 == key) {
            return texture.clone();
        }
        let texture = p
            .ctx()
            .load_texture("overview", band_image(src), TextureOptions::LINEAR);
        if cache.len() >= 16 {
            cache.remove(0);
        }
        cache.push((key, texture.clone()));
        texture
    });
    let y = base - height;
    let rect = Rect::from_min_max(pos2(x0, y), pos2(x0 + width, base + height / 24.));
    let mut left = rect;
    left.max.x = x0 + width * progress.clamp(0., 1.);
    let mut right = rect;
    right.min.x = left.max.x;
    for (part, tint) in [
        (left, Color32::WHITE.gamma_multiply(0.45)),
        (right, Color32::WHITE),
    ] {
        if part.width() > 0. {
            p.with_clip_rect(part).image(
                texture.id(),
                rect,
                Rect::from_min_max(pos2(0., 0.), pos2(1., 1.)),
                tint,
            );
        }
    }
}
