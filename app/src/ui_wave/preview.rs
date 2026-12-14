//! The browser shares the deck overview raster. Hold the visible images,
//! not the complete waveforms. A newly analysed track has a fresh Arc
//! even when the filename, duration and row ID have stayed the same.

use super::overview::{band_image, quick_colour_image};
use crate::db::Db;
use crate::model::{WaveOverview, Waveform};
use crate::theme::*;
use eframe::egui::{self, pos2, Color32, ColorImage, Painter, Rect, TextureHandle, TextureOptions};
use std::sync::Arc;

const CACHE_LIMIT: usize = 160;

#[derive(Clone)]
enum Image {
    Measured(Arc<TextureHandle>),
    Legacy(egui::Mesh),
}

struct Cached {
    id: i64,
    data: Arc<[u8]>,
    mode: u8,
    size: PreviewSize,
    image: Image,
}

#[derive(Clone, Copy, PartialEq)]
struct PreviewSize {
    points: [usize; 2],
    retina: bool,
}

impl PreviewSize {
    fn bitmap(self, full: ColorImage) -> ColorImage {
        let row = resize(full, self.points);
        if self.retina {
            double_pixels(row)
        } else {
            row
        }
    }

    fn options(self) -> TextureOptions {
        if self.retina {
            TextureOptions::NEAREST
        } else {
            TextureOptions::LINEAR
        }
    }
}

// Drawing 1,200 native gradients per track on the UI thread can stall a
// scroll by several frames. Show the quick version immediately and refine
// each texture once. A weak handle cannot update a reused row or keep an
// evicted texture alive.
#[cfg(target_os = "macos")]
mod gradients {
    use super::*;
    use std::sync::{mpsc, OnceLock, Weak};

    pub(super) struct Job {
        pub texture: Weak<TextureHandle>,
        pub columns: Vec<[u8; 6]>,
        pub mode: u8,
        pub size: PreviewSize,
        pub ctx: egui::Context,
    }

    impl Job {
        fn render(self) {
            if self.texture.strong_count() == 0 {
                return;
            }
            let full = crate::ui_wave::overview::colour_image(&self.columns, self.mode);
            let preview = self.size.bitmap(full);
            if let Some(texture) = self.texture.upgrade() {
                texture.as_ref().clone().set(preview, self.size.options());
                self.ctx
                    .request_repaint_after(std::time::Duration::from_millis(16));
            }
        }

        pub(super) fn enqueue(self) {
            static QUEUE: OnceLock<Option<mpsc::Sender<Job>>> = OnceLock::new();
            let queue = QUEUE.get_or_init(|| {
                let (tx, rx) = mpsc::channel::<Job>();
                std::thread::Builder::new()
                    .name("waveform previews".into())
                    .spawn(move || {
                        for job in rx {
                            job.render();
                        }
                    })
                    .ok()?;
                Some(tx)
            });
            if let Some(tx) = queue {
                // Only entries still in the bounded cache need rendering.
                // The worker skips stale requests after a long scroll.
                let _ = tx.send(self);
            }
        }
    }
}

pub(crate) fn draw(p: &Painter, rect: Rect, db: &Db, id: i64, data: &Arc<[u8]>, mode: u8) {
    thread_local! {
        static CELLS: std::cell::RefCell<std::collections::VecDeque<Cached>> = Default::default();
    }
    let n = rect.width() as usize;
    let size = PreviewSize {
        points: [n, rect.height() as usize],
        retina: p.ctx().pixels_per_point() == 2.,
    };
    if size.points.contains(&0) {
        return;
    }
    let image = CELLS.with(|items| {
        let items = &mut *items.borrow_mut();
        let entry = if let Some(i) = items.iter().position(|e| {
            e.id == id && e.mode == mode && e.size == size && Arc::ptr_eq(data, &e.data)
        }) {
            items.remove(i).unwrap()
        } else {
            let image = if let Some(src) = db.wave_overview(id, mode >= 2) {
                let image = match &src {
                    WaveOverview::Bands(columns) => band_image(columns),
                    WaveOverview::Colour(columns) => quick_colour_image(columns, mode),
                };
                let texture = Arc::new(p.ctx().load_texture(
                    "preview",
                    size.bitmap(image),
                    size.options(),
                ));
                #[cfg(target_os = "macos")]
                if let WaveOverview::Colour(columns) = src {
                    gradients::Job {
                        texture: Arc::downgrade(&texture),
                        columns,
                        mode,
                        size,
                        ctx: p.ctx().clone(),
                    }
                    .enqueue();
                }
                Image::Measured(texture)
            } else {
                Image::Legacy(legacy(data, n, rect.height(), mode))
            };
            if items.len() >= CACHE_LIMIT {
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

// At 2x, the four neighbouring samples are a quarter and three quarters
// of a point from each pixel centre. The browser interpolates the stored
// sRGB channels directly. Leaving it to the GPU filters in linear light,
// which makes short transients too bright. Keep alpha premultiplied.
fn double_pixels(src: ColorImage) -> ColorImage {
    let [w, h] = src.size;
    let mut dst = ColorImage::new([w * 2, h * 2], Color32::TRANSPARENT);
    let neighbour = |i: usize, len: usize| {
        if i % 2 == 0 {
            (i / 2).saturating_sub(1)
        } else {
            (i / 2 + 1).min(len - 1)
        }
    };
    for y in 0..h * 2 {
        let row = y / 2 * w;
        let next = neighbour(y, h) * w;
        for x in 0..w * 2 {
            let col = x / 2;
            let other = neighbour(x, w);
            let a = src.pixels[row + col];
            let b = src.pixels[row + other];
            let c = src.pixels[next + col];
            let d = src.pixels[next + other];
            let channel = |i: usize| {
                ((9 * u16::from(a[i])
                    + 3 * (u16::from(b[i]) + u16::from(c[i]))
                    + u16::from(d[i])
                    + 8)
                    / 16) as u8
            };
            dst.pixels[y * 2 * w + x] =
                Color32::from_rgba_premultiplied(channel(0), channel(1), channel(2), channel(3));
        }
    }
    dst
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

    #[test]
    fn retina_preserves_the_border_and_interpolates_encoded_edges() {
        let mut src = ColorImage::new([2, 2], Color32::TRANSPARENT);
        src.pixels[0] = Color32::WHITE;
        let img = double_pixels(src);
        assert_eq!(img.size, [4, 4]);
        assert_eq!(img.pixels[0], Color32::WHITE);
        assert_eq!(img.pixels[1].to_array(), [191; 4]);
        assert_eq!(img.pixels[5].to_array(), [143; 4]);
        assert_eq!(img.pixels[10].to_array(), [16; 4]);
        assert_eq!(img.pixels[15], Color32::TRANSPARENT);
    }
}
