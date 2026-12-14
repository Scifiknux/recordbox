//! The FX layouts use a 1280 pt design width and fixed vertical coordinates.
//! Each child rounds its own edges before scaling its controls.
use super::{Lay, Rect};
use eframe::egui::pos2;

impl Lay {
    pub(super) fn at(self, x: f32, y: f32, w: f32) -> Self {
        let mut child = self.sub(x, w);
        child.y0 += y;
        child
    }

    // Keep child coordinates in the original design space.
    pub(super) fn section(self, x: f32, w: f32) -> Self {
        let child = self.sub(x, w);
        Self {
            x0: child.x0 - x * child.k,
            ..child
        }
    }
}

pub(super) struct BeatRow {
    pub units: [Lay; 2],
    pub releases: [Option<Lay>; 2],
    pub tempos: [Lay; 2],
    pub master: Option<(Lay, Lay)>,
    pub gutters: [Option<Rect>; 2],
}

impl BeatRow {
    pub fn new(r: Rect, tall: bool, master: bool) -> Self {
        let row = Lay {
            x0: r.min.x,
            y0: r.min.y,
            k: r.width() / 1280.0,
        };
        let (w, x2) = if master {
            (541.0, 739.0)
        } else {
            (639.0, 641.0)
        };
        let units = [row.sub(0.0, w), row.sub(x2, w)];
        let y = if tall { 11.0 } else { 0.0 };
        let releases = units.map(|l| (!master).then(|| l.at(441.0, y, 99.0)));
        let tempos = units.map(|l| l.at(if master { 442.0 } else { 540.0 }, y, 99.0));
        let centre = master.then(|| {
            let (x, y) = if tall { (639.0, 12.0) } else { (640.0, 0.0) };
            (row.at(542.0, y, 98.0), row.at(x, y, 98.0))
        });
        let gap = |left: f32, right: f32| {
            Rect::from_min_max(pos2(left, r.top()), pos2(right, r.bottom()))
        };
        let gutters = if master {
            let left = row.x0 + (541.0 * row.k).floor();
            let right = units[1].x0;
            [Some(gap(left, left + 2.0)), Some(gap(right - 2.0, right))]
        } else {
            [Some(gap(row.r(0.0, 0.0, w, 0.0).max.x, units[1].x0)), None]
        };
        Self {
            units,
            releases,
            tempos,
            master: centre,
            gutters,
        }
    }
}

pub(super) struct Slot {
    pub name: Rect,
    pub list: Rect,
    pub level: Rect,
    pub down: Rect,
    pub value: Rect,
    pub up: Rect,
    pub captions: Option<(Rect, Rect)>,
}

impl Slot {
    pub fn new(unit: Lay, slot: usize, tall: bool) -> Self {
        let l = unit.section(157.0, 283.0);
        // Single and the first multi slot share a position.
        let i = if slot == 3 { 0 } else { slot };
        let dx = [0.0, 95.0, 188.0][i];
        let (top, level, x, y, w) = if tall {
            (8.0, 47.0, 191.0 + dx, 49.0, 18.0)
        } else {
            (2.0, 25.0, 190.0 + dx, 29.0, 16.0)
        };
        let mut name = l.r(163.0 + dx, top, 70.0, 18.0);
        name.max.x -= 2.0;
        let captions = tall.then(|| {
            let level = l.r([161.0, 258.0, 351.0][i], 36.0, 32.0, 11.0);
            let beat = if i == 0 {
                l.r(201.0, 36.0, 40.0, 11.0)
            } else {
                l.r(x + 2.0, 36.0, 56.0, 11.0)
            };
            (level, beat)
        });
        Self {
            name,
            list: l.r(233.0 + dx, top, w, 18.0),
            level: l.r(167.0 + dx, level, 20.0, 20.0),
            down: l.r(x, y, 15.0, 16.0),
            value: l.r(x + 2.0, y, 56.0, 16.0),
            up: l.r(x + 45.0, y, 15.0, 16.0),
            captions,
        }
    }
}

/// One or two rows of effects. The compact row uses the measured combined
/// layout and the full one uses the independent selector and channel panels.
pub(super) struct ColourRow {
    row: Lay,
    body: Lay,
    pub tall: bool,
    pub multi: bool,
}

pub(super) struct ColourChannel {
    pub title: Rect,
    pub knob: Rect,
    pub name: Rect,
    pub list: Rect,
}

impl ColourRow {
    pub fn new(r: Rect, multi: bool) -> Self {
        let tall = r.height() > 24.0;
        let row = Lay {
            x0: r.min.x,
            y0: r.min.y,
            k: r.width() / 1280.0,
        };
        let body = match (tall, multi) {
            (true, true) => row.section(224.0, 900.0),
            (true, false) => row.section(299.0, 917.0),
            (false, _) => row,
        };
        Self {
            row,
            body,
            tall,
            multi,
        }
    }

    pub fn modes(&self) -> [Rect; 2] {
        let l = self.row;
        if self.tall {
            [12.0, 38.0].map(|y| l.r(59.0, y, 24.0, 24.0))
        } else if self.multi {
            [70.0, 101.0].map(|x| l.r(x, 3.0, 26.0, 18.0))
        } else {
            [70.0, 90.0].map(|x| l.r(x, 3.0, 18.0, 18.0))
        }
    }

    pub fn choices(&self) -> [Rect; 2] {
        if self.tall {
            [117.0, 185.0].map(|x| self.row.r(x, 27.0, 66.0, 18.0))
        } else {
            [152.0, 220.0].map(|x| self.row.r(x, 3.5, 66.0, 16.0))
        }
    }

    pub fn param(&self) -> (Rect, Rect, f32) {
        let l = self.body;
        match (self.tall, self.multi) {
            (true, true) => (
                l.r(224.0, 12.0, 53.0, 12.0),
                l.r(233.0, 35.0, 32.0, 30.0),
                12.6,
            ),
            (true, false) => (
                l.r(583.0, 13.0, 44.0, 10.0),
                l.r(592.0, 32.0, 26.0, 24.0),
                9.6,
            ),
            (false, true) => (
                l.r(143.0, 1.0, 42.0, 22.0),
                l.r(185.0, 1.0, 22.0, 22.0),
                7.6,
            ),
            (false, false) => (
                l.r(439.0, 1.0, 42.0, 22.0),
                l.r(481.0, 1.0, 22.0, 22.0),
                7.6,
            ),
        }
    }

    pub fn selector(&self) -> (Rect, Rect) {
        if self.tall {
            // Without a hardware bank, CFXSelectorComponent lays the single
            // name and arrow out in 209 design points inside the 181 pt child.
            let mut l = self.body.sub(299.0, 181.0);
            l.k *= 181.0 / 209.0;
            let mut name = l.r(89.0, 29.0, 86.0, 18.0);
            let list = l.r(175.0, 29.0, 32.0, 18.0);
            name.max.x = list.min.x - 1.0;
            (name, list)
        } else {
            let mut name = self.row.r(323.0, 4.0, 58.0, 16.0);
            name.min.x += 1.0;
            name.max.x -= 4.0;
            (name, self.row.r(381.0, 4.0, 16.0, 16.0))
        }
    }

    pub fn single(&self, i: usize) -> (Rect, Rect) {
        let l = self.body;
        if self.tall {
            let x = [641.0, 720.0, 800.0, 880.0, 960.0, 1040.0][i];
            (
                l.r(x - 6.0, 13.0, 44.0, 10.0),
                l.r(x, if i == 0 { 29.0 } else { 28.0 }, 32.0, 30.0),
            )
        } else {
            let x = [560.0, 640.0, 720.0, 799.0, 879.0, 959.0][i];
            (l.r(x - 22.0, 0.0, 21.0, 24.0), l.r(x, 1.0, 22.0, 22.0))
        }
    }

    pub fn channel(&self, i: usize) -> ColourChannel {
        let l = self.body;
        if self.tall {
            let c = l.at([317.0, 428.0, 540.0, 653.0, 765.0, 877.0][i], 12.0, 86.0);
            ColourChannel {
                title: c.r(0.0, 26.0, 53.0, 17.0),
                knob: c.r(53.0, 23.0, 32.0, 30.0),
                name: c.r(2.0, 0.0, 64.0, 18.0),
                list: c.r(66.0, 0.0, 18.0, 18.0),
            }
        } else {
            let c = Lay {
                x0: l.x0 + (227.0 + 139.0 * i as f32) * l.k,
                ..l
            };
            ColourChannel {
                title: c.r(0.0, 0.0, 20.0, 24.0),
                knob: c.r(110.0, 1.0, 22.0, 22.0),
                name: c.r(21.0, 3.0, 68.0, 18.0),
                list: c.r(89.0, 3.0, 18.0, 18.0),
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use eframe::egui::vec2;

    #[test]
    fn colour_channels_keep_their_controls_in_their_own_row() {
        for width in [960.0, 1280.0, 1366.0, 1512.0, 1920.0] {
            for height in [24.0, 74.0] {
                for multi in [false, true] {
                    let r = Rect::from_min_size(pos2(0.0, 29.0), vec2(width, height));
                    let row = ColourRow::new(r, multi);
                    let [a, b] = row.modes();
                    assert!(r.contains_rect(a) && r.contains_rect(b));
                    assert_eq!(a.left() == b.left(), height == 74.0);
                    let (param, knob, _) = row.param();
                    assert!(r.contains_rect(param) && r.contains_rect(knob));
                    let mut right = knob.right();
                    for i in 0..6 {
                        if multi {
                            let c = row.channel(i);
                            assert!(
                                r.contains_rect(c.knob)
                                    && r.contains_rect(c.name)
                                    && r.contains_rect(c.list)
                            );
                            assert!(right < c.title.left());
                            right = c.knob.right().max(c.list.right());
                        } else {
                            let (label, k) = row.single(i);
                            assert!(r.contains_rect(k) && r.contains_rect(label));
                            assert!(right < label.left());
                            right = k.right();
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn shared_release_has_its_own_bpm_in_the_centre() {
        for width in [960.0, 1280.0, 1366.0, 1512.0, 1920.0] {
            for tall in [false, true] {
                let r = Rect::from_min_size(
                    pos2(0.0, 29.0),
                    vec2(width, if tall { 74.0 } else { 49.0 }),
                );
                let row = BeatRow::new(r, tall, true);
                assert!(row.releases.iter().all(Option::is_none));
                let (rel, bpm) = row.master.unwrap();
                assert_eq!(rel.y0, if tall { 41.0 } else { 29.0 });
                assert_eq!(rel.y0, bpm.y0);
                assert!(row.tempos[0].r(6.0, 0.0, 88.0, 0.0).right() < rel.x0);
                assert!(rel.r(81.0, 0.0, 16.0, 0.0).right() < bpm.r(6.0, 0.0, 88.0, 0.0).left());
                assert!(bpm.r(6.0, 0.0, 88.0, 0.0).right() < row.units[1].x0);
                let normal = BeatRow::new(r, tall, false);
                assert!(normal.master.is_none());
                assert!(normal.releases.iter().all(Option::is_some));
                for u in 0..2 {
                    let slot = Slot::new(normal.units[u], 2, tall);
                    assert_eq!(slot.name.top(), if tall { 37.0 } else { 31.0 });
                    assert_eq!(slot.up.top(), if tall { 78.0 } else { 58.0 });
                    assert_eq!(slot.captions.is_some(), tall);
                    assert!(slot.level.bottom() <= r.bottom());
                    assert!(slot.list.right() <= normal.releases[u].unwrap().x0 + 1.0);
                }
            }
        }
    }
}
