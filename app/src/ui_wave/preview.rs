//! The browser shares the deck overview raster. Hold the visible images,
//! not the complete waveforms. A newly analysed track has a fresh Arc
//! even when the filename, duration and row ID have stayed the same.

use super::overview::{band_image, colour_image};
use crate::db::Db;
use crate::model::{WaveOverview, Waveform};
use crate::theme::*;
use eframe::egui::{self, pos2, Color32, ColorImage, Painter, Rect, TextureHandle, TextureOptions};
use std::sync::Arc;

#[derive(Clone)]
enum Image {
    Measured(TextureHandle),
    Legacy(egui::Mesh),
}

struct Cached {
    id: i64,
    data: Arc<[u8]>,
    mode: u8,
    size: [usize; 2],
    image: Image,
}

pub(crate) fn draw(p: &Painter, rect: Rect, db: &Db, id: i64, data: &Arc<[u8]>, mode: u8) {
    thread_local! {
        static CELLS: std::cell::RefCell<std::collections::VecDeque<Cached>> = Default::default();
    }
    let n = rect.width() as usize;
    let size = [n, rect.height() as usize];
    let image = CELLS.with(|items| {
        let items = &mut *items.borrow_mut();
        let entry = if let Some(i) = items.iter().position(|e| {
            e.id == id && e.mode == mode && e.size == size && Arc::ptr_eq(data, &e.data)
        }) {
            items.remove(i).unwrap()
        } else {
            let image = if let Some(src) = db.wave_overview(id, mode >= 2) {
                let image = match src {
                    WaveOverview::Bands(columns) => band_image(&columns),
                    WaveOverview::Colour(columns) => colour_image(&columns, mode),
                };
                Image::Measured(p.ctx().load_texture(
                    "preview",
                    resize(image, size),
                    TextureOptions::LINEAR,
                ))
            } else {
                Image::Legacy(legacy(data, n, rect.height(), mode))
            };
            if items.len() >= 160 {
                items.pop_front();
            }
            Cached {
                id,
                data: data.clone(),
                mode,
                size,
                image,
            }
        };
        let image = entry.image.clone();
        items.push_back(entry);
        image
    });
    match image {
        Image::Measured(texture) => {
            p.image(
                texture.id(),
                rect,
                Rect::from_min_max(pos2(0., 0.), pos2(1., 1.)),
                Color32::WHITE,
            );
        }
        Image::Legacy(mut mesh) if !mesh.is_empty() => {
            mesh.translate(rect.left_bottom().to_vec2());
            p.add(egui::Shape::mesh(mesh));
        }
        _ => {}
    }
}

// PreviewComponent rescales its image to the row in whole points before
// the Retina backing scale. Integrate the source footprint in both axes
// so a short peak is retained even if it falls between screen pixels.
fn resize(src: ColorImage, [w, h]: [usize; 2]) -> ColorImage {
    let [width, height] = src.size;
    let mut result = ColorImage::new([w, h], Color32::TRANSPARENT);
    let area = width * height;
    for y in 0..h {
        let top = y * height;
        let bottom = top + height;
        for x in 0..w {
            let left = x * width;
            let right = left + width;
            let mut sums = [0usize; 4];
            for j in top / h..bottom.div_ceil(h) {
                let dy = bottom.min((j + 1) * h) - top.max(j * h);
                for i in left / w..right.div_ceil(w) {
                    let dx = right.min((i + 1) * w) - left.max(i * w);
                    for (sum, value) in sums.iter_mut().zip(src.pixels[j * width + i].to_array()) {
                        *sum += value as usize * dx * dy;
                    }
                }
            }
            let [r, g, b, a] = sums.map(|v| ((v + area / 2) / area) as u8);
            result.pixels[y * w + x] = Color32::from_rgba_premultiplied(r, g, b, a);
        }
    }
    result
}

fn display_columns(pv: &[u8]) -> Vec<[u8; 4]> {
    match pv.len() {
        3200 => pv.as_chunks::<8>().0.iter().map(Waveform::disp).collect(),
        1600 => pv.as_chunks::<4>().0.to_vec(),
        _ => vec![],
    }
}

fn legacy(pv: &[u8], n: usize, hh: f32, wave_color: u8) -> egui::Mesh {
    let src = display_columns(pv);
    if src.is_empty() {
        return egui::Mesh::default();
    }
    let len = src.len().max(1);
    let cols: Vec<[u8; 4]> = (0..n)
        .map(|i| {
            let a = i * len / n;
            let b = ((i + 1) * len / n).max(a + 1).min(len);
            // Mostly the mean of the columns under each pixel, which keeps the
            // track's shape (the maximum alone flattens loud music into a solid
            // block), with some of the maximum so single hits still stand out.
            let part = src.get(a..b).unwrap_or(&[]);
            let mut m = [0u8; 4];
            for k in 0..4 {
                let mean = part.iter().map(|f| f[k] as f32).sum::<f32>() / part.len().max(1) as f32;
                let peak = part.iter().map(|f| f[k]).max().unwrap_or(0) as f32;
                m[k] = (0.6 * mean + 0.4 * peak) as u8;
            }
            m
        })
        .collect();
    let base = 0.0_f32;
    let mut bars = crate::ui_kit::Bars::new();
    for (k, v) in cols.iter().enumerate() {
        let x = k as f32 + 0.5;
        if wave_color == 2 {
            // 3Band, as rekordbox's preview stacks it (reference 02): the low band
            // stands on the base in blue, the mid band sits on top of it in orange
            // and the highs on top of that in white. Display levels carry the
            // gains 1 / 1.5 / 2.6, taken out again here.
            let f = |b: u8, g: f32| b as f32 / 255.0 / g;
            let mut y = base;
            for (h, cc) in [
                (f(v[1], 1.0) * 0.46, WAVE_LOW),
                (f(v[2], 1.5) * 0.40, WAVE_MID),
                (f(v[3], 2.6) * 0.75, WAVE_HIGH),
            ] {
                let top = y - h * hh;
                if h > 0.0 {
                    bars.column(x, top, y, cc);
                }
                y = top;
            }
        } else {
            for (h, cc) in crate::ui_player::wave_bars(wave_color, *v) {
                bars.column(x, base, base - h * hh, cc);
            }
        }
    }

    bars.into_mesh()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rms_is_not_a_second_preview_column() {
        let value = [190, 160, 100, 30, 90, 80, 55, 18];
        let display = Waveform::disp(&value);
        assert_eq!(display_columns(&value.repeat(400)), vec![display; 400]);
        assert_eq!(display_columns(&display.repeat(400)), vec![display; 400]);
        assert!(display_columns(&[0; 7]).is_empty());
    }

    #[test]
    fn narrow_hit_between_screen_pixels_survives_downsampling() {
        let mut line = ColorImage::new([9, 1], Color32::TRANSPARENT);
        line.pixels[4] = Color32::WHITE;
        let small = resize(line, [2, 1]);
        assert_eq!(small.pixels[0], small.pixels[1]);
        assert_eq!(small.pixels[0].a(), 28);
    }
}
