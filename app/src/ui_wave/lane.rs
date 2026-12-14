//! Lay out one enlarged waveform. The source is split into 256 ms
//! images with an integer number of columns. Drawing at fractional
//! width keeps the envelopes stationary in track time while scrolling.

use super::{display, Detail};
use crate::analysis::rb_wave::{colour, zoom};
use eframe::egui::{pos2, Color32, Mesh, Painter, Rect};
use std::ops::Range;

pub(crate) struct Lane {
    pub range: Range<f32>,
    pub baseline: f32,
    pub vertical: bool,
    pub half: bool,
    pub down: bool,
    pub full: f32,
    pub duration: f64,
    pub pps: f64,
    /// Screen position of time zero. Keep this in double precision
    /// at high zoom levels near the end of a long recording.
    pub zero: f64,
}

impl Lane {
    fn rect(&self, a: f32, b: f32, top: f32, bottom: f32) -> Rect {
        let (x, y) = (self.baseline - top, self.baseline - bottom);
        if self.vertical {
            Rect::from_min_max(pos2(x, a), pos2(y, b))
        } else {
            Rect::from_min_max(pos2(a, x), pos2(b, y))
        }
    }

    fn solid(&self, mesh: &mut Mesh, a: f32, b: f32, h: f32, c: Color32) {
        if h <= 0. || c.a() == 0 {
            return;
        }
        let (u, v) = if !self.half {
            (h * 0.5, -h * 0.5)
        } else if self.down {
            (0., -h)
        } else {
            (h, 0.)
        };
        mesh.add_colored_rect(self.rect(a, b, u, v), c);
    }

    fn colour(&self, mesh: &mut Mesh, a: f32, b: f32, layer: colour::Layer) {
        let colour::Layer {
            top,
            bottom,
            edge,
            centre,
        } = layer;
        if top <= bottom || edge[3] == 0 {
            return;
        }
        let to_color = |[r, g, b, a]: [u8; 4]| Color32::from_rgba_unmultiplied(r, g, b, a);
        let c = to_color(edge);
        if edge == centre {
            mesh.add_colored_rect(self.rect(a, b, top, bottom), c);
            return;
        }
        // Two triangles per half, sharing the centre pair of vertices.
        let mid = (top + bottom) * 0.5;
        let index = mesh.vertices.len() as u32;
        for (y, colour) in [(top, c), (mid, to_color(centre)), (bottom, c)] {
            let y = self.baseline - y;
            for x in [a, b] {
                let at = if self.vertical {
                    pos2(y, x)
                } else {
                    pos2(x, y)
                };
                mesh.colored_vertex(at, colour);
            }
        }
        for start in [index, index + 2] {
            mesh.add_triangle(start, start + 1, start + 2);
            mesh.add_triangle(start + 2, start + 1, start + 3);
        }
    }
}

impl Detail<'_> {
    pub(crate) fn paint(&mut self, p: &Painter, lane: Lane) {
        if !lane.pps.is_finite()
            || lane.pps <= 0.
            || !lane.zero.is_finite()
            || lane.range.is_empty()
        {
            return;
        }
        let mut mesh = Mesh::default();
        if let Some(z) = self.zoom {
            let width = lane.pps * zoom::TILE_MS as f64 / 1000.;
            let columns = (width.floor() as usize).clamp(1, 16384);
            let pitch = width / columns as f64;
            let start = lane.range.start as f64;
            let end = lane.range.end as f64;
            let first = ((start - lane.zero) / width).floor().max(0.) as usize;
            let last = (((end - lane.zero) / width).ceil().max(0.) as usize)
                .min(z.len().div_ceil(zoom::TILE_MS));
            let mut reader = z.reader(self.wave.measured.as_ref().map(|w| w.gain));
            let mut peaks = Vec::new();
            for tile in first..last {
                let x = lane.zero + tile as f64 * width;
                let colour = self.mode < 2;
                if colour {
                    let data = if self.mode == 0 { &z.blue } else { &z.colour };
                    peaks.clear();
                    peaks.extend((0..columns).map(|i| {
                        let (a, b) = zoom::tile_span(tile, i, columns);
                        colour::column(data, a, b)
                    }));
                }
                let mut blue = (self.mode == 0).then(|| colour::Blue::new(columns, z.tile_samples));
                for i in 0..columns {
                    let left = (x + i as f64 * pitch).max(start);
                    let right = (x + (i + 1) as f64 * pitch).min(end);
                    let (a, b) = zoom::tile_span(tile, i, columns);
                    if a >= z.len() {
                        break;
                    }
                    let full = lane.full.max(1.);
                    if colour {
                        let layers =
                            colour::layers(&peaks, i, full, lane.half, lane.down, blue.as_mut());
                        if right > left {
                            for l in layers {
                                lane.colour(&mut mesh, left as f32, right as f32, l);
                            }
                        }
                    } else if right > left {
                        let levels = reader.column(a, b);
                        for (h, c) in zoom::layers(levels, full, lane.half) {
                            lane.solid(&mut mesh, left as f32, right as f32, h, display(c));
                        }
                    }
                }
            }
        } else {
            // Imported device waveforms, legacy caches and source
            // previews while the deck's fine data is being computed.
            let mut a = lane.range.start;
            while a < lane.range.end {
                let t0 = (a as f64 - lane.zero) / lane.pps;
                if t0 <= lane.duration {
                    if let Some(layers) = self.at(t0, t0 + 1. / lane.pps, lane.full, lane.half) {
                        for (h, c) in layers {
                            lane.solid(&mut mesh, a, a + 1., h, c);
                        }
                    }
                }
                a += 1.;
            }
        }
        if !mesh.is_empty() {
            p.add(eframe::egui::Shape::mesh(mesh));
        }
    }
}
