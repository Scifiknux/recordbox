//! The grid panel edits a fixed list in whole milliseconds. Its half/double
//! rules differ from those used to choose the analysis tempo range.
use super::App;
use crate::model::{Beat, BeatGrid};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Tick {
    number: u8,
    tempo: u16,
    ms: i64,
}

fn ms(t: f64) -> i64 {
    i64::from(crate::export::anlz::ms(t))
}

impl From<&Beat> for Tick {
    fn from(b: &Beat) -> Tick {
        Tick {
            number: b.beat,
            tempo: (b.bpm * 100.0).round() as u16,
            ms: ms(b.time),
        }
    }
}

fn nearest(ticks: &[Tick], time: i64) -> usize {
    let i = ticks.partition_point(|b| b.ms < time);
    if i > 0 && (i == ticks.len() || time - ticks[i - 1].ms <= ticks[i].ms - time) {
        i - 1
    } else {
        i
    }
}

fn renumber(ticks: &mut [Tick], index: usize, number: u8) {
    let mut n = (number - 1 + 4 - (index % 4) as u8) % 4 + 1;
    for beat in ticks {
        beat.number = n;
        n = n % 4 + 1;
    }
}

/// Only a selected beat with a following interval is a timing reference.
fn marker(ticks: &[Tick], index: Option<usize>) -> Option<usize> {
    index.filter(|&i| i < ticks.len().saturating_sub(1))
}

fn marker_time(ticks: &[Tick], index: Option<usize>) -> Option<i64> {
    marker(ticks, index).map(|i| ticks[i].ms)
}

fn select_nearest(ticks: &[Tick], time: Option<i64>) -> Option<usize> {
    time.filter(|_| !ticks.is_empty())
        .map(|t| nearest(ticks, t))
}

/// Rebuild both sides of a selected 1.1 position. The prefix retains its
/// times, and is numbered back from the partial edit boundary. The original
/// action truncates the tempo of rebuilt beats, but rounds the extension.
fn marked_bpm(ticks: &mut Vec<Tick>, start: usize, origin: usize, bpm: f64) -> Option<()> {
    let pivot = ticks[origin].ms;
    let limit = ticks[start].ms;
    let step = 60000.0 / bpm;
    let tempo = (bpm * 100.0) as u16;
    let at = |i: i64| pivot + rounded_ms(step, i - origin as i64);
    let mut first = start as i64;
    while at(first - 1) >= limit {
        first -= 1;
        if first < -1_000_000 {
            return None;
        }
    }
    let mut rebuilt = ticks[..start].to_vec();
    for t in &mut rebuilt {
        t.tempo = tempo;
    }
    renumber(&mut rebuilt, start, 1);
    for i in first..ticks.len() as i64 {
        let ms = at(i);
        if ms >= limit {
            // The reference supplies no number before the old first beat.
            // Continue the four-beat cycle backwards for these new entries.
            let number = ticks.get(i as usize).map_or_else(
                || (i + i64::from(ticks[0].number) - 1).rem_euclid(4) as u8 + 1,
                |t| t.number,
            );
            rebuilt.push(Tick { number, tempo, ms });
        }
    }
    *ticks = rebuilt;
    Some(())
}

/// With a 1.1 position the interval tool measures the distance to that
/// beat (or its successor when the cursor sits on it). The prior range
/// includes the first selected beat. New intervals must exceed 120 ms.
fn marked_interval(
    ticks: &mut Vec<Tick>,
    start: usize,
    focus: usize,
    delta: i64,
    end: i64,
    origin: usize,
) -> Option<()> {
    let pivot = ticks[origin].ms;
    let ref_idx = if focus == origin { focus + 1 } else { focus };
    let span = (ticks[ref_idx].ms - pivot).abs() + delta;
    let step = span as f64 / ref_idx.abs_diff(origin) as f64;
    if !(60000.0 / 499.0..=1500.0).contains(&step) {
        return None;
    }
    let tempo = (6000000. / step).round_ties_even() as u16;
    let prefix = if start == 0 { 0 } else { start + 1 };
    let boundary = if start == 0 { 0 } else { ticks[start].ms + 120 };
    let mut rebuilt = ticks[..prefix].to_vec();
    for t in &mut rebuilt {
        t.tempo = tempo;
    }
    let spacing = rounded_ms(step, 1);
    for (i, t) in ticks.iter().enumerate().skip(prefix) {
        let ms = pivot + rounded_ms(step, i as i64 - origin as i64);
        if ms < boundary || (prefix > 0 && ms == boundary) {
            continue;
        }
        if rebuilt.len() == prefix {
            // The reference rounds one period first, then steps in whole
            // milliseconds through any gap at the partial edit boundary.
            let mut next = ms - spacing;
            while next > boundary {
                if rebuilt.len() - prefix > 1_000_000 {
                    return None;
                }
                rebuilt.push(Tick {
                    number: 0,
                    tempo,
                    ms: next,
                });
                next -= spacing;
            }
            rebuilt[prefix..].reverse();
        }
        rebuilt.push(Tick {
            number: t.number,
            tempo,
            ms,
        });
    }
    if rebuilt.len() > prefix {
        let mut next = rebuilt.last()?.ms + spacing;
        while next < end {
            if rebuilt.len().saturating_sub(ticks.len()) > 1_000_000 {
                return None;
            }
            rebuilt.push(Tick {
                number: 0,
                tempo,
                ms: next,
            });
            next += spacing;
        }
    }
    // Renumber backwards from the beat at or just before 1.1. Some
    // inserted beats after it have no assigned number in the original.
    let i = rebuilt.partition_point(|b| b.ms <= pivot).saturating_sub(1);
    let number = rebuilt[i].number;
    renumber(&mut rebuilt[..=i], i, number);
    for j in i + 1..rebuilt.len() {
        if rebuilt[j].number == 0 {
            rebuilt[j].number = rebuilt[j - 1].number % 4 + 1;
        }
    }
    *ticks = rebuilt;
    Some(())
}

/// moveBeatPos clips both edges and extrapolates the actual intervals at
/// the ends. Only one beat can be added at the front, several at the end.
fn move_beats(
    ticks: &mut Vec<Tick>,
    start: usize,
    delta: i64,
    end: i64,
    origin: &mut Option<usize>,
) -> Option<()> {
    if start >= ticks.len() {
        return None;
    }
    let at = marker_time(ticks, *origin);
    for t in &mut ticks[start..] {
        t.ms = t.ms.checked_add(delta)?;
    }
    // The panel clamps to the end as it moves each entry, and cuts
    // through the penultimate entry if the final one overflowed.
    if ticks.last()?.ms > end {
        ticks.pop();
    }
    ticks.retain(|t| t.ms >= 0);
    for t in &mut *ticks {
        t.ms = t.ms.min(end);
    }
    let first = *ticks.first()?;
    if let Some(second) = ticks.get(1) {
        let prev = first.ms - (second.ms - first.ms);
        if prev >= 0 && prev < first.ms {
            ticks.insert(
                0,
                Tick {
                    number: (first.number + 2) % 4 + 1,
                    ms: prev,
                    ..first
                },
            );
        }
    }
    let mut last = *ticks.last()?;
    let interval = last.ms - ticks.iter().rev().nth(1).map_or(0, |b| b.ms);
    if interval > 0 {
        // An abnormal terminal interval in a damaged file must not turn a
        // single click into an unbounded allocation.
        if (end - last.ms) / interval > 1_000_000 {
            return None;
        }
        while last.ms + interval <= end {
            last.ms += interval;
            last.number = last.number % 4 + 1;
            ticks.push(last);
        }
    }
    *origin = select_nearest(ticks, at);
    Some(())
}

fn scale(
    ticks: &mut Vec<Tick>,
    start: usize,
    double: bool,
    end: i64,
    origin: &mut Option<usize>,
) -> Option<()> {
    let at = marker_time(ticks, *origin);
    let n = ticks.get(start)?.number;
    let tail = ticks.split_off(start);
    let first_number = if double {
        for (i, beat) in tail.iter().enumerate() {
            let span = match tail.get(i + 1) {
                Some(next) => next.ms - beat.ms,
                None if i > 0 => beat.ms - tail[i - 1].ms,
                None => end - beat.ms,
            };
            let current = Tick {
                tempo: beat.tempo.checked_mul(2)?,
                ..*beat
            };
            ticks.push(current);
            ticks.push(Tick {
                ms: current.ms + span / 2,
                ..current
            });
        }
        if n == 1 || n == 3 {
            1
        } else {
            3
        }
    } else {
        // The panel starts on an odd beat in the bar, even when that
        // means discarding the first beat inside the selection.
        let skip = usize::from(n == 2 || n == 4);
        ticks.extend(tail.into_iter().skip(skip).step_by(2).map(|t| Tick {
            tempo: t.tempo / 2,
            ..t
        }));
        if n == 1 || n == 4 {
            1
        } else {
            4
        }
    };
    renumber(ticks, start, first_number);
    *origin = select_nearest(ticks, at);
    move_beats(ticks, start, 0, end, origin)
}

// The original uses a fused multiply-add with an IEEE double rounding
// constant. Rounding the product first moves some halfway beats by 1 ms.
fn rounded_ms(period: f64, count: i64) -> i64 {
    const MAGIC: f64 = 6755399441055744.0;
    (period.mul_add(count as f64, MAGIC) - MAGIC) as i64
}

fn retime(ticks: &mut [Tick], period: f64, tempo: u16) {
    let first = ticks[0].ms;
    for (i, beat) in ticks.iter_mut().enumerate() {
        beat.ms = first + rounded_ms(period, i as i64);
        beat.tempo = tempo;
    }
}

/// Typing a BPM anchors the editable region's first beat, independent of
/// the playhead position. Continue after the final original beat if needed.
fn apply_bpm(
    ticks: &mut Vec<Tick>,
    start: usize,
    value: f64,
    end: i64,
    origin: &mut Option<usize>,
) -> Option<()> {
    let bpm = f64::from(value as f32);
    if !(40.0..=499.).contains(&bpm) {
        return None;
    }
    let tempo = (bpm * 100.0).round_ties_even() as u16;
    if ticks.is_empty() {
        ticks.push(Tick {
            number: 1,
            tempo,
            ms: 0,
        });
    }
    if start >= ticks.len() {
        return None;
    }
    let period = 60000.0 / bpm;
    if let Some(i) = marker(ticks, *origin) {
        let at = ticks[i].ms;
        marked_bpm(ticks, start, i, bpm)?;
        *origin = select_nearest(ticks, Some(at));
    } else {
        retime(&mut ticks[start..], period, tempo);
    }
    let last = *ticks.last()?;
    let mut number = last.number;
    for i in 1.. {
        let ms = last.ms + rounded_ms(period, i as i64);
        if ms > end {
            break;
        }
        if i > 1_000_000 {
            return None;
        }
        number = number % 4 + 1;
        ticks.push(Tick { number, tempo, ms });
    }
    ticks.retain(|b| b.ms <= end);
    Some(())
}

/// Expand or shrink the span from the fixed beat to the beat nearest the
/// cursor. The control's unit is milliseconds of travel at the cursor.
fn interval(
    ticks: &mut Vec<Tick>,
    start: usize,
    focus: usize,
    delta: i64,
    end: i64,
    origin: &mut Option<usize>,
) -> Option<()> {
    if focus <= start || focus >= ticks.len() {
        return None;
    }
    let delta = delta.clamp(-120, 120);
    if let Some(i) = marker(ticks, *origin) {
        let at = ticks[i].ms;
        marked_interval(ticks, start, focus, delta, end, i)?;
        *origin = select_nearest(ticks, Some(at));
        return Some(());
    }
    let span = ticks[focus].ms - ticks[start].ms + delta;
    let step = span as f64 / (focus - start) as f64;
    if !(60000.0 / 499.0..=1500.0).contains(&step) {
        return None;
    }
    let tempo = (6000000.0 / step).round_ties_even() as u16;
    retime(&mut ticks[start..], step, tempo);
    move_beats(ticks, start, 0, end, origin)
}

fn finish(ticks: &[Tick], before: &[Beat]) -> Option<BeatGrid> {
    if ticks.is_empty() || ticks.windows(2).any(|p| p[1].ms < p[0].ms) {
        return None;
    }
    // A bar renumbering retains fractions. Moving a beat or changing the
    // tempo invalidates the old extended grid for the entire track.
    let keep = ticks.len() == before.len()
        && ticks.iter().zip(before).all(|(t, b)| {
            let old = Tick::from(b);
            t.ms == old.ms && t.tempo == old.tempo
        });
    let listed = ticks
        .iter()
        .enumerate()
        .map(|(i, t)| {
            let time = if keep {
                before[i].time
            } else {
                t.ms as f64 / 1000.0
            };
            (time, f64::from(t.tempo) / 100.0, t.number)
        })
        .collect();
    Some(BeatGrid::from_timed_beats(listed))
}

impl App {
    fn editor_ticks(&self) -> Vec<Tick> {
        self.deck.beats.iter().map(Tick::from).collect()
    }

    fn edited_grid(&self, ticks: &[Tick], origin: Option<usize>) -> Option<BeatGrid> {
        let mut g = finish(ticks, &self.deck.beats)?;
        g.bar_origin = origin.filter(|&i| i < ticks.len());
        Some(g)
    }

    /// Set 1.1 Bars in Performance mode selects a beat, renumbers the bar
    /// cycle and seeks to the selected beat. No beat is moved or added.
    pub fn grid_set_bar_origin(&mut self) {
        if !self.grid_editable() {
            return;
        }
        let pos = self.pos();
        if pos < 0.0 || pos >= self.deck.duration || self.deck.beats.is_empty() {
            self.toast_err("Invalid operation. Cannot set to the 1.1 Bars position where there is no Beatgrid.");
            return;
        }
        let mut ticks = self.editor_ticks();
        let index = nearest(&ticks, ms(pos));
        renumber(&mut ticks, index, 1);
        if let Some(mut g) = finish(&ticks, &self.deck.beats) {
            g.bar_origin = Some(index);
            if g.current_list() != self.deck.grid.current_list()
                || g.bar_origin != self.deck.grid.bar_origin
            {
                self.push_grid(g);
            }
            if let Some(b) = self.deck.beats.get(index) {
                self.seek(b.time);
            }
        }
    }

    fn commit_ticks(&mut self, ticks: &[Tick], origin: Option<usize>) {
        if let Some(grid) = self.edited_grid(ticks, origin) {
            if grid.current_list() != self.deck.grid.current_list()
                || grid.bar_origin != self.deck.grid.bar_origin
            {
                self.push_grid(grid);
            }
        }
    }

    /// Selecting the partial range snaps the nearest beat to the cursor
    /// and fixes that index until the range changes or another track loads.
    pub fn grid_adjust_from(&mut self, partial: bool) {
        if !partial {
            self.deck.x.grid_start = None;
            return;
        }
        if !self.grid_editable() || self.deck.beats.is_empty() {
            return;
        }
        let mut ticks = self.editor_ticks();
        let mut origin = self.deck.grid.bar_origin;
        let at = ms(self.pos());
        let index = nearest(&ticks, at);
        let delta = at - ticks[index].ms;
        if move_beats(
            &mut ticks,
            index,
            delta,
            ms(self.deck.duration),
            &mut origin,
        )
        .is_some()
        {
            self.commit_ticks(&ticks, origin);
            self.deck.x.grid_start = Some(index);
        }
    }

    pub fn grid_shift(&mut self, seconds: f64) {
        if !self.grid_editable() || !seconds.is_finite() {
            return;
        }
        let mut ticks = self.editor_ticks();
        let mut origin = self.deck.grid.bar_origin;
        let start = self.deck.x.grid_start.unwrap_or(0);
        if move_beats(
            &mut ticks,
            start,
            (seconds * 1000.).round() as i64,
            ms(self.deck.duration),
            &mut origin,
        )
        .is_some()
        {
            self.commit_ticks(&ticks, origin);
        }
    }

    pub fn grid_center(&mut self) {
        self.align_beat(false);
    }

    pub fn grid_set_downbeat(&mut self) {
        if self.deck.grid.is_empty() {
            let Some(tid) = self.deck.track else { return };
            if self.track(tid).is_some_and(|t| t.grid_locked) {
                self.toast_err("The beat grid is locked (Analysis Lock). Unlock it to edit.");
                return;
            }
            let bpm = self
                .track(tid)
                .map(|t| t.bpm)
                .filter(|b| *b > 0.0)
                .unwrap_or(120.0);
            self.push_grid(BeatGrid::constant(self.pos(), bpm, 1));
        } else {
            self.align_beat(true);
        }
    }

    fn align_beat(&mut self, downbeat: bool) {
        if !self.grid_editable() || self.deck.beats.is_empty() {
            return;
        }
        let mut ticks = self.editor_ticks();
        let mut origin = self.deck.grid.bar_origin;
        let at = ms(self.pos());
        let delta = at - ticks[nearest(&ticks, at)].ms;
        let start = self.deck.x.grid_start.unwrap_or(0);
        if move_beats(
            &mut ticks,
            start,
            delta,
            ms(self.deck.duration),
            &mut origin,
        )
        .is_none()
        {
            return;
        }
        if downbeat {
            let current = nearest(&ticks, at);
            renumber(&mut ticks, current, 1);
        }
        self.commit_ticks(&ticks, origin);
    }

    pub fn grid_set_bpm(&mut self, bpm: f64) {
        if !(40.0..=499.0).contains(&bpm) {
            self.toast_err("BPM value should be between 40 and 499.");
            return;
        }
        let Some(id) = self.deck.track else {
            return;
        };
        if self.track(id).is_some_and(|t| t.grid_locked) {
            self.toast_err("The beat grid is locked (Analysis Lock). Unlock it to edit.");
            return;
        }
        let mut ticks = self.editor_ticks();
        let mut origin = self.deck.grid.bar_origin;
        let start = self.deck.x.grid_start.unwrap_or(0);
        if apply_bpm(&mut ticks, start, bpm, ms(self.deck.duration), &mut origin).is_some() {
            self.commit_ticks(&ticks, origin);
        }
    }

    pub fn grid_interval(&mut self, delta_ms: i64) {
        if delta_ms == 0 || self.dialogs.confirm_grid.is_some() || !self.grid_editable() {
            return;
        }
        let Some(track) = self.deck.track else { return };
        let start = self.deck.x.grid_start.unwrap_or(0);
        let mut ticks = self.editor_ticks();
        let mut origin = self.deck.grid.bar_origin;
        let Some(&anchor) = ticks.get(start) else {
            return;
        };
        let pos = ms(self.pos());
        if pos < anchor.ms || start + 1 >= ticks.len() {
            return;
        }
        let focus = nearest(&ticks, pos).max(start + 1);
        let dynamic = ticks[start..].iter().any(|b| b.tempo != anchor.tempo);
        if interval(
            &mut ticks,
            start,
            focus,
            delta_ms,
            ms(self.deck.duration),
            &mut origin,
        )
        .is_none()
        {
            self.toast_err("BPM value should be between 40 and 499.");
            return;
        }
        if dynamic {
            if let Some(after) = self.edited_grid(&ticks, origin) {
                self.dialogs.confirm_grid = Some(super::PendingGridEdit {
                    deck: self.px.active,
                    track,
                    start: self.deck.x.grid_start,
                    before: self.deck.grid.clone(),
                    after,
                });
            }
        } else {
            self.commit_ticks(&ticks, origin);
        }
    }

    pub(crate) fn confirm_grid_interval(&mut self, accept: bool) {
        let Some(pending) = self.dialogs.confirm_grid.take() else {
            return;
        };
        if !accept || pending.deck >= self.deck_count() {
            return;
        }
        self.with_deck(pending.deck, |app| {
            // Playback may continue and a new track may even have been loaded
            // while the prompt was open. Only apply the exact edit shown.
            if app.deck.track == Some(pending.track)
                && app.deck.x.grid_start == pending.start
                && app.deck.grid.anchors_key() == pending.before.anchors_key()
                && app.deck.grid.current_list() == pending.before.current_list()
                && app.deck.grid.bar_origin == pending.before.bar_origin
                && app.grid_editable()
            {
                app.push_grid(pending.after);
            }
        });
    }

    pub fn grid_double_half(&mut self, double: bool) {
        if !self.grid_editable() {
            return;
        }
        let start = self.deck.x.grid_start.unwrap_or(0);
        let mut ticks = self.editor_ticks();
        let mut origin = self.deck.grid.bar_origin;
        let range = if double {
            2000..=24950
        } else {
            8000..=u16::MAX
        };
        if ticks.iter().skip(start).any(|b| !range.contains(&b.tempo)) {
            self.toast_err("BPM value should be between 40 and 499.");
            return;
        }
        if scale(
            &mut ticks,
            start,
            double,
            ms(self.deck.duration),
            &mut origin,
        )
        .is_some()
        {
            self.commit_ticks(&ticks, origin);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample(first: u8) -> Vec<Tick> {
        [11, 512, 1015, 1520, 2027, 2536]
            .into_iter()
            .enumerate()
            .map(|(i, ms)| Tick {
                number: (first - 1 + i as u8) % 4 + 1,
                tempo: 12001 + i as u16,
                ms,
            })
            .collect()
    }

    #[test]
    fn half_follows_the_bar_and_rounds_down_to_hundredths() {
        let mut a = sample(2);
        scale(&mut a, 0, false, 2877, &mut None).unwrap();
        assert_eq!(
            a,
            vec![
                Tick {
                    number: 4,
                    tempo: 6001,
                    ms: 512
                },
                Tick {
                    number: 1,
                    tempo: 6002,
                    ms: 1520
                },
                Tick {
                    number: 2,
                    tempo: 6003,
                    ms: 2536
                },
            ]
        );
        let mut b = sample(1);
        scale(&mut b, 1, false, 2877, &mut None).unwrap();
        assert_eq!(
            b[0],
            Tick {
                number: 3,
                tempo: 12001,
                ms: 11
            }
        );
        assert_eq!(
            b[1],
            Tick {
                number: 4,
                tempo: 6001,
                ms: 1015
            }
        );
        assert!(scale(&mut sample(1), 5, false, 2877, &mut None).is_none());
    }

    #[test]
    fn double_uses_real_intervals_and_keeps_the_prefix() {
        let mut a = sample(1);
        scale(&mut a, 2, true, 2877, &mut None).unwrap();
        assert_eq!(
            a.iter().map(|b| b.ms).collect::<Vec<_>>(),
            [11, 512, 1015, 1267, 1520, 1773, 2027, 2281, 2536, 2790]
        );
        assert_eq!(
            a[0],
            Tick {
                number: 3,
                tempo: 12001,
                ms: 11
            }
        );
        assert_eq!(
            a[3],
            Tick {
                number: 2,
                tempo: 24006,
                ms: 1267
            }
        );
    }

    #[test]
    fn move_observes_bounds_and_renumber_only_preserves_fractions() {
        let mut a = sample(1);
        move_beats(&mut a, 0, -11, 3040, &mut None).unwrap();
        assert_eq!(a.first().unwrap().ms, 0);
        assert_eq!(a.last().unwrap().ms, 3034);
        let before = a
            .iter()
            .enumerate()
            .map(|(index, b)| Beat {
                time: (b.ms * 1000 + 123) as f64 / 1e6,
                beat: b.number,
                bpm: f64::from(b.tempo) / 100.0,
                index,
            })
            .collect::<Vec<_>>();
        renumber(&mut a, 2, 1);
        let g = finish(&a, &before).unwrap();
        assert_eq!(g.listed[0], (0.000123, 120.01, 3));
        move_beats(&mut a, 2, 3, 3040, &mut None).unwrap();
        let g = finish(&a, &before).unwrap();
        assert_eq!(g.listed[0], (0., 120.01, 3));
        assert_eq!(g.listed[2].0, 1.007);
        assert_eq!(nearest(&a, 0), 0);
        assert_eq!(nearest(&a, 3040), a.len() - 1);
    }

    #[test]
    fn interval_changes_work_in_milliseconds_and_preserve_the_fixed_region() {
        let mut a = sample(1);
        interval(&mut a, 1, 3, 10, 2900, &mut None).unwrap();
        assert_eq!(a[0], sample(1)[0]);
        assert_eq!((a[1].ms, a[2].ms, a[3].ms), (512, 1021, 1530));
        assert_eq!(a[1].tempo, 11788);
        assert_eq!(rounded_ms(3439. / 6., 3), 1719);
        assert!(interval(&mut a, 1, 1, 1, 2900, &mut None).is_none());
        assert!(apply_bpm(&mut a, 0, 500., 2900, &mut None).is_none());
        apply_bpm(&mut a, 1, 126.5, 2900, &mut None).unwrap();
        assert_eq!((a[0].ms, a[1].ms, a[2].ms), (11, 512, 986));
        assert_eq!(a[2].tempo, 12650);
    }

    #[test]
    fn typing_and_stretching_about_a_bar_keep_it_fixed() {
        let ticks = (0..8)
            .map(|i| Tick {
                ms: 11 + i * 500,
                tempo: 12000,
                number: (i as u8 + 1) % 4 + 1,
            })
            .collect::<Vec<_>>();
        let mut origin = Some(3);
        let mut grid = ticks.clone();
        apply_bpm(&mut grid, 0, 131.89, 3999, &mut origin).unwrap();
        assert_eq!(origin, Some(3));
        assert_eq!((grid[0].ms, grid[3].ms, grid[8].ms), (146, 1511, 3786));
        assert_eq!((grid[0].tempo, grid[8].tempo), (13188, 13189));
        let mut grid = ticks.clone();
        interval(&mut grid, 0, 5, 30, 3999, &mut origin).unwrap();
        assert_eq!(origin, Some(2));
        assert_eq!((grid[0].ms, grid[2].ms, grid[4].ms), (481, 1511, 2541));
        assert_eq!(grid[2].number, 1);
        let mut grid = ticks;
        origin = Some(3);
        interval(&mut grid, 2, 5, -10, 3999, &mut origin).unwrap();
        assert_eq!(origin, Some(3));
        assert_eq!(grid[2].ms, 1011);
        assert_eq!(
            (grid.last().unwrap().ms, grid.last().unwrap().number),
            (3986, 2)
        );
    }

    #[test]
    fn extra_beats_before_the_old_start_extend_the_bar_cycle() {
        let mut grid = sample(1);
        let mut origin = Some(4);
        apply_bpm(&mut grid, 0, 300., 2877, &mut origin).unwrap();
        let i = origin.unwrap();
        assert!(i > 4);
        assert_eq!((grid[i].ms, grid[i].number), (sample(1)[4].ms, 1));
        assert!(grid
            .windows(2)
            .all(|pair| pair[1].number == pair[0].number % 4 + 1));
    }

    #[test]
    #[ignore = "requires the private grid panel oracle"]
    fn compare_grid_panel_edits() {
        let dir = std::path::PathBuf::from(
            std::env::var_os("PREPDECK_GRID_ORACLE").expect("set PREPDECK_GRID_ORACLE"),
        );
        let input = std::fs::read_to_string(dir.join("edits.in")).unwrap();
        let output = std::fs::read_to_string(dir.join("edits.out")).unwrap();
        assert_eq!(input.lines().count(), output.lines().count());
        let mut checked = 0;
        let mut rejected = 0;
        let mut total = 0;
        let mut missing = 0;
        let mut errors = std::collections::BTreeMap::new();
        let parse = |v: &[i64]| -> Vec<Tick> {
            v.chunks_exact(3)
                .map(|t| Tick {
                    number: t[0] as u8,
                    tempo: t[1] as u16,
                    ms: t[2],
                })
                .collect()
        };
        for (l, r) in input.lines().zip(output.lines()) {
            let v = l[1..]
                .split_whitespace()
                .map(|s| s.parse::<i64>().unwrap())
                .collect::<Vec<_>>();
            let w = r
                .split_whitespace()
                .map(|s| s.parse::<i64>().unwrap())
                .collect::<Vec<_>>();
            let op = l.as_bytes()[0];
            let marked = op.is_ascii_uppercase();
            let kind = op.to_ascii_lowercase();
            let header = 4 + usize::from(marked);
            assert_eq!(
                v.len(),
                header + v[3] as usize * 3 + usize::from(kind == b'i')
            );
            assert_eq!(w.len(), 3 + w[1] as usize * 3);
            let mut a = parse(&v[header..]);
            let mut origin = marked.then(|| v[4] as usize - 1);
            let start = v[2] as usize;
            let ok = match kind {
                b'b' => apply_bpm(&mut a, start, v[1] as f64 / 100.0, v[0], &mut origin).is_some(),
                b'i' => interval(
                    &mut a,
                    start,
                    *v.last().unwrap() as usize,
                    v[1],
                    v[0],
                    &mut origin,
                )
                .is_some(),
                b'm' => move_beats(&mut a, start, v[1], v[0], &mut origin).is_some(),
                b'd' | b'h' => scale(&mut a, start, kind == b'd', v[0], &mut origin).is_some(),
                b'r' => {
                    renumber(&mut a, start, 1);
                    true
                }
                _ => unreachable!(),
            };
            checked += 1;
            let expected = parse(&w[3..]);
            let expected_origin = (w[2] > 0).then(|| w[2] as usize - 1);
            let diff = a
                .iter()
                .zip(&expected)
                .enumerate()
                .find(|(_, (actual, reference))| {
                    actual.ms != reference.ms
                        || actual.tempo != reference.tempo
                        || (reference.number != 0 && actual.number != reference.number)
                        || !(1..=4).contains(&actual.number)
                });
            if ok != (w[0] != 0)
                || (ok
                    && (origin != expected_origin || diff.is_some() || a.len() != expected.len()))
            {
                let count = errors.entry(op as char).or_insert(0);
                *count += 1;
                if *count <= 2 {
                    eprintln!("case {checked}: {} accepted {ok}/{}, len {}/{}, origin {:?}/{expected_origin:?} diff {diff:?}", op as char, w[0], a.len(), expected.len(), origin);
                }
            }
            if ok {
                total += a.len();
                missing += expected.iter().filter(|b| b.number == 0).count();
            } else {
                rejected += 1;
            }
        }
        assert!(checked > 0);
        eprintln!("grid edits: {checked} cases, {rejected} rejected, {total} output beats, {missing} without assigned numbers");
        assert!(errors.is_empty(), "mismatches {errors:?}");
    }
}
