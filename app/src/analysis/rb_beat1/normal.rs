//! Last check on a new Normal beat list, before key detection.

use super::{phase, TempoAnalysis};
use crate::model::BeatGrid;

impl TempoAnalysis {
    /// The local Normal job checks where the drums fall after converting
    /// the tempo range and before key detection splits the music into bars.
    pub(in crate::analysis) fn correct_phase(&mut self, dec: &crate::audio::Decoded) {
        use crate::phrase_rb::{caller_accepts, first_bar_index, grid_input, reader_stage_a};
        let Some(list) = self.grid.as_ref().and_then(BeatGrid::current_list) else {
            return;
        };
        if list.len() < 8 || !matches!(dec.sr, 44100 | 48000) {
            return;
        }
        let (time, bpm, beat) = list[0];
        let mut first = crate::model::Beat {
            time,
            bpm,
            beat,
            index: 0,
        };
        if let Some(windows) = &self.key_beats {
            if let Some(b) = windows.first() {
                first.time = b.ms as f64 / 1000.;
                first.beat = b.num as u8;
                // No octave fits the requested range. The temporary
                // voting list begins with beats at twice the input tempo.
                if windows.len() != list.len() {
                    first.bpm *= 2.;
                }
            }
        }
        let Some((tempo, ms, bar)) = grid_input(&[first], self.bpm) else {
            return;
        };
        if !caller_accepts(
            tempo,
            ms,
            crate::analysis::analysed_frames(dec.frames()) as i64,
            dec.sr as i64,
        ) {
            return;
        }
        let x = reader_stage_a(&dec.samples, dec.sr as i32);
        let Some((start, downbeat)) =
            phase::adjust(&x, dec.sr as f64 / 8., tempo as f64 * 0.01, ms, bar)
        else {
            return;
        };
        let number = (bar != downbeat).then(|| first_bar_index(downbeat as u8) as u8);
        self.shift_phase(start - ms, number);
    }

    /// The correction changes only whole milliseconds and beat numbers.
    /// Preserve sub-millisecond positions, the original tempo, and any
    /// separate key windows. Never re-generate additional beats at either end.
    fn shift_phase(&mut self, delta: i32, first: Option<u8>) {
        if delta == 0 && first.is_none() {
            return;
        }
        let Some(grid) = self.grid.as_mut() else {
            return;
        };
        let Some(list) = grid.current_list() else {
            return;
        };
        if list.is_empty() || grid.anchors.len() != 1 {
            return;
        }
        let shift = |t: f64| ((t * 1e6).round() + delta as f64 * 1000.) / 1e6;
        if shift(list[0].0) < 0. {
            return;
        }
        let number = |i: usize, beat: u8| first.map_or(beat, |n| (n - 1 + (i % 4) as u8) % 4 + 1);
        if let Some(windows) = &mut self.key_beats {
            for (i, b) in windows.iter_mut().enumerate() {
                b.ms = b.ms.saturating_add_signed(delta);
                b.num = number(i, b.num as u8) as u16;
            }
        }
        for (i, (t, _, n)) in grid.listed.iter_mut().enumerate() {
            *t = shift(*t);
            *n = number(i, *n);
        }
        // A doubled grid can have an extra midpoint before the old
        // anchor. Start the editable grid at the first listed beat.
        grid.anchors[0].time = grid.listed[0].0;
        grid.anchors[0].beat = grid.listed[0].2;
        grid.listed_for = grid.anchors_key();
    }
}

#[cfg(test)]
mod phase_tests {
    use super::*;

    #[test]
    fn correction_preserves_fractions_and_key_windows() {
        let grid = BeatGrid::from_timed_beats(vec![(0.374999, 120., 4), (0.875001, 120., 1)]);
        let mut job = TempoAnalysis::plain((120., Some(grid)));
        job.key_beats = Some(vec![
            crate::key::key_rb::GridBeat { ms: 374, num: 4 },
            crate::key::key_rb::GridBeat { ms: 874, num: 1 },
        ]);
        job.shift_phase(-250, Some(2));
        let grid = job.grid.as_mut().unwrap();
        assert_eq!(
            grid.current_list().unwrap(),
            &[(0.124999, 120., 2), (0.625001, 120., 3)]
        );
        assert_eq!((grid.anchors[0].time, grid.anchors[0].beat), (0.124999, 2));
        let keys = job.key_beats.as_ref().unwrap();
        assert_eq!(
            (keys[0].ms, keys[0].num, keys[1].ms, keys[1].num),
            (124, 2, 624, 3)
        );
        grid.anchors[0].beat = 3;
        assert!(grid.current_list().is_none());
        job.shift_phase(50, None);
        assert_eq!(job.grid.unwrap().listed[0].0, 0.124999);
    }
}
