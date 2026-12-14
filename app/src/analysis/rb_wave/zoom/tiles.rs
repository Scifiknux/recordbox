//! The player builds a vertex list at one column per millisecond. It
//! combines the *drawn layers* of adjacent columns at lower zoom levels.
//! The highest peak and the colour of a group need not be from the same
//! sample. See WaveViewPrepare::run1 and OpenGLWaveImage::resizeWaveVertices.

use super::{layers, Zoom, TILE_MS};
use crate::analysis::rb_wave::colour::{self, Layer};
use std::sync::{Arc, Mutex};

type Column = [Layer; 3];

#[derive(Clone, Copy, PartialEq)]
pub(crate) struct Style {
    pub mode: u8,
    pub full: f32,
    pub half: bool,
    pub down: bool,
    pub gain: Option<[u16; 3]>,
}

struct Tile {
    start: usize,
    group: usize,
    style: Style,
    data: Arc<[Column]>,
}

// 32.768 s, longer than a complete Export view. Bounded even on long
// recordings. Zoom data belongs to the loaded deck, so a new track can
// never inherit a cached tile. Only drawing code uses this lock.
#[derive(Default)]
pub(super) struct Cache(Mutex<Vec<Option<Tile>>>);

impl Zoom {
    pub(crate) fn tile(&self, index: usize, target: usize, style: Style) -> Arc<[Column]> {
        const SLOTS: usize = 128;
        let start = index.saturating_mul(TILE_MS);
        if start >= self.len() {
            return Arc::from([]);
        }
        let group = TILE_MS.div_ceil(target.max(1));
        let mut cache = self.tiles.0.lock().unwrap();
        if cache.is_empty() {
            cache.resize_with(SLOTS, || None);
        }
        let slot = &mut cache[index % SLOTS];
        if let Some(old) = slot {
            if (old.start, old.group, old.style) == (start, group, style) {
                return old.data.clone();
            }
        }
        let data = self.prepare(start, group, style);
        *slot = Some(Tile {
            start,
            group,
            style,
            data: data.clone(),
        });
        data
    }

    fn prepare(&self, start: usize, group: usize, style: Style) -> Arc<[Column]> {
        let length = self.len().saturating_sub(start).min(TILE_MS);
        let mut out = Vec::with_capacity(length.div_ceil(group));
        let mut reader = self.reader(style.gain);
        let mut blue = (style.mode == 0).then(|| colour::Blue::new(TILE_MS, self.tile_samples));
        let source = if style.mode == 0 {
            &self.blue
        } else {
            &self.colour
        };
        let bands = style.mode >= 2;
        let mut peaks = [[0; 5]; TILE_MS];
        if !bands {
            for (i, peak) in peaks[..length].iter_mut().enumerate() {
                *peak = colour::column(source, start + i, start + i + 1);
            }
        }
        for i in 0..length {
            let col = if bands {
                let values = reader.column(start + i, start + i + 1);
                layers(values, style.full, style.half).map(|(h, [r, g, b])| {
                    let (top, bottom) = if !style.half {
                        (h * 0.5, -h * 0.5)
                    } else if style.down {
                        (0., -h)
                    } else {
                        (h - 1., -1.)
                    };
                    let c = [r, g, b, 255];
                    Layer {
                        top,
                        bottom,
                        edge: c,
                        centre: c,
                    }
                })
            } else {
                let mut col =
                    colour::layers(&peaks, i, style.full, style.half, style.down, blue.as_mut());
                if style.mode == 0 {
                    // The inner Blue gradients become more transparent at
                    // low zoom. Opacity uses the nominal group length.
                    for layer in &mut col[1..] {
                        let alpha = (255 / group) as u8;
                        layer.edge[3] = alpha;
                        layer.centre[3] = alpha;
                    }
                }
                col
            };
            let n = i % group + 1;
            if n == 1 {
                out.push(col);
            } else {
                combine(out.last_mut().unwrap(), col, n, bands);
            }
        }
        out.into()
    }
}

fn combine(prev: &mut Column, col: Column, count: usize, bands: bool) {
    // The integer weight and truncation after each step both matter.
    // Even a solid colour can change slightly across zoom levels.
    let w = ((count + 254) / count) as u32;
    for (old, new) in prev.iter_mut().zip(col) {
        if old.top < old.bottom {
            (old.top, old.bottom) = (new.top, new.bottom);
        } else if new.top >= new.bottom {
            old.top = old.top.max(new.top);
            old.bottom = old.bottom.min(new.bottom);
        }
        if bands {
            let inv = 256 - (255 * w >> 8);
            for (a, b) in old.edge[..3].iter_mut().zip(new.edge) {
                let mixed = (u32::from(*a) * inv >> 8) + (u32::from(b) * w >> 8);
                *a = mixed.min(255) as u8;
            }
            old.centre = old.edge;
        } else {
            for (acc, value) in [(&mut old.edge, new.edge), (&mut old.centre, new.centre)] {
                for (a, b) in acc.iter_mut().zip(value) {
                    *a = ((u32::from(*a) * (256 - w) + u32::from(b) * w) >> 8) as u8;
                }
            }
        }
    }
}

#[cfg(test)]
mod tests;
