//! Lossless library storage for full beat lists. Most synced grids have a
//! single tempo. The beat number then cycles, and the observed intervals
//! differ from the nominal one by only a few microseconds. Keep those signed
//! differences beside the original anchor. Older readers still see the
//! original anchor. Variable tempo and sub-microsecond edits use normal JSON.
use crate::model::{BeatGrid, GridAnchor};
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize)]
struct Steady {
    anchors: [GridAnchor; 1],
    #[serde(default, skip_serializing_if = "Option::is_none")]
    bar_origin: Option<usize>,
    interval_delta_us: Vec<i32>,
}

fn micros(time: f64) -> Option<i64> {
    let us = (time * 1e6).round() as i64;
    (us >= 0 && us <= u32::MAX as i64 * 1000 + 999 && us as f64 / 1e6 == time).then_some(us)
}

fn interval(anchor: GridAnchor) -> Option<i64> {
    if !(1..=4).contains(&anchor.beat) || !(1.0..=655.35).contains(&anchor.bpm) {
        return None;
    }
    Some((60e6 / anchor.bpm).round() as i64)
}

impl Steady {
    fn pack(grid: &BeatGrid) -> Option<Self> {
        let &[a] = grid.anchors.as_slice() else {
            return None;
        };
        let list = grid.current_list()?;
        if list.first() != Some(&(a.time, a.bpm, a.beat)) {
            return None;
        }
        let step = interval(a)?;
        let mut prev = micros(a.time)?;
        let mut deltas = Vec::with_capacity(list.len() - 1);
        for (i, &(time, bpm, beat)) in list.iter().skip(1).enumerate() {
            let next = micros(time)?;
            if next <= prev || bpm != a.bpm || beat != (a.beat + (i % 4) as u8) % 4 + 1 {
                return None;
            }
            deltas.push(i32::try_from(next - prev - step).ok()?);
            prev = next;
        }
        Some(Self {
            anchors: [a],
            bar_origin: grid.bar_origin,
            interval_delta_us: deltas,
        })
    }

    fn unpack(self) -> Option<BeatGrid> {
        let [a] = self.anchors;
        let step = interval(a)?;
        let mut t = micros(a.time)?;
        let mut beat = a.beat;
        let mut list = Vec::with_capacity(self.interval_delta_us.len() + 1);
        list.push((a.time, a.bpm, beat));
        for delta in self.interval_delta_us {
            let length = step + i64::from(delta);
            if length <= 0 {
                return None;
            }
            t = t.checked_add(length)?;
            beat = beat % 4 + 1;
            list.push((t as f64 / 1e6, a.bpm, beat));
        }
        let mut g = BeatGrid::with_listed(vec![a], list);
        g.bar_origin = self.bar_origin.filter(|&i| i < g.listed.len());
        Some(g)
    }
}

pub(crate) fn encode(grid: &BeatGrid) -> serde_json::Result<String> {
    match Steady::pack(grid) {
        Some(row) => serde_json::to_string(&row),
        None => serde_json::to_string(grid),
    }
}

pub(crate) fn decode(row: &str) -> Option<BeatGrid> {
    // Grid rows contain only numeric values. The field distinguishes the
    // compact representation without parsing existing long lists twice.
    if row.contains("\"interval_delta_us\"") {
        serde_json::from_str::<Steady>(row).ok()?.unpack()
    } else {
        serde_json::from_str::<BeatGrid>(row).ok()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn precise_constant_grid_is_small_and_lossless() {
        let anchor = GridAnchor {
            time: 0.05345,
            bpm: 131.22,
            beat: 3,
        };
        let list = (0..1000)
            .map(|i| {
                (
                    (53450 + i * 457249 + (i % 5)) as f64 / 1e6,
                    131.22,
                    ((2 + i) % 4 + 1) as u8,
                )
            })
            .collect();
        let g = BeatGrid::with_listed(vec![anchor], list);
        let text = encode(&g).unwrap();
        let old = serde_json::to_string(&g).unwrap();
        assert!(text.len() * 4 < old.len());
        assert_eq!(decode(&text).unwrap().current_list(), g.current_list());
        assert_eq!(decode(&old).unwrap().current_list(), g.current_list());
        assert_eq!(
            serde_json::from_str::<BeatGrid>(&text)
                .unwrap()
                .anchors_key(),
            g.anchors_key()
        );
        for i in 0..5 {
            let mut modified = g.clone();
            match i {
                0 => modified.anchors[0].time += 0.010,
                1 => modified.listed[15].0 += 1.0 / 44100.0,
                2 => modified.listed[15].1 = 150.0,
                3 => modified.listed[15].2 = 1,
                _ => modified.listed[15].0 += 86400.0,
            }
            let encoded = encode(&modified).unwrap();
            assert!(!encoded.contains("interval_delta_us"));
            assert_eq!(modified.listed, decode(&encoded).unwrap().listed);
        }
    }
}
