//! Cue placement after analysis. All times are whole milliseconds from the beat list.
//! A ranked list is a separate input. Phrase boundaries alone do not supply its scores.

#[derive(Clone, Debug)]
pub(super) struct Point {
    pub slot: i32, // A–P are 0–15. A memory cue has no slot.
    pub ms: u32,
    pub comment: String,
}

pub(super) struct Rules {
    pub memory: bool,
    pub limit: u8,
    pub first: bool,
    pub comments: bool,
}

pub(super) enum Selection<'a> {
    /// A zero interval means the first downbeat only.
    Manual(u8),
    /// Ordered by score, highest first. Only the placement step has been verified.
    #[allow(dead_code)]
    Ranked(&'a [u32]),
}

/// The user's chosen 1.1 is a zero-based beat index, independent of the
/// track's first downbeat. Otherwise derive the downbeat from the opening beat.
pub(super) fn origin(phase: u8, chosen: Option<usize>) -> usize {
    chosen.unwrap_or(match phase {
        2 => 3,
        3 => 2,
        4 => 1,
        _ => 0,
    })
}

// Memory duplicates normally include both ends of a 5 ms window.
// When the lower bound would be negative only exact matches count.
fn same_memory(ms: u32, other: u32) -> bool {
    ms == other || (ms >= 5 && ms.abs_diff(other) <= 5)
}

impl Rules {
    pub(super) fn place(
        &self,
        beats: &[u32],
        first: usize,
        selection: Selection<'_>,
        mut hot_slots: u16,
        occupied_memory: &[u32],
    ) -> Vec<Point> {
        let Some(&downbeat) = beats.get(first) else { return vec![] };
        let limit = usize::from(self.limit.min(if self.memory { 10 } else { 16 }));
        let mut points = Vec::new();
        let mut add = |ms: u32, bar: Option<usize>| {
            let slot = if self.memory {
                if occupied_memory.len() + points.len() >= 10
                    || occupied_memory.iter().any(|&old| same_memory(ms, old))
                    || points.iter().any(|p: &Point| same_memory(ms, p.ms))
                {
                    return;
                }
                -1
            } else {
                let free = hot_slots.trailing_ones();
                if free == 16 {
                    return;
                }
                hot_slots |= 1 << free;
                free as i32
            };
            let comment = match bar {
                _ if !self.comments => String::new(),
                Some(0) => "1.1Bars".into(),
                Some(n) => format!("1.1Bars+{n}"),
                None => "CUE(Auto)".into(),
            };
            points.push(Point { slot, ms, comment });
        };
        match selection {
            Selection::Manual(every) => {
                // A skipped first cue does not reduce the repeat count.
                let start = usize::from(!self.first);
                for n in start..start + limit {
                    if n > 0 && every == 0 {
                        break;
                    }
                    let bar = n * usize::from(every);
                    let Some(&ms) = beats.get(first + 4 * bar) else { break };
                    add(ms, Some(bar));
                }
            }
            Selection::Ranked(ranked) if !ranked.is_empty() && limit > 0 => {
                // Reserve the first slot before taking the top scores. Only
                // the remaining choices are sorted into playback order.
                let mut rest = ranked.to_vec();
                if self.first {
                    add(downbeat, None);
                    if let Some(i) = rest.iter().position(|&ms| ms == downbeat) {
                        rest.remove(i);
                    }
                }
                rest.truncate(limit - usize::from(self.first));
                rest.sort_unstable();
                for ms in rest {
                    add(ms, None);
                }
            }
            _ => {}
        }
        points
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn beats() -> Vec<u32> {
        (0..150).map(|i: u32| 131 + 500 * i + 50 * i.saturating_sub(35)).collect()
    }

    #[test]
    fn repeats_follow_beats_past_a_tempo_change_and_skip_occupied_slots() {
        let rules = Rules { memory: false, limit: 4, first: true, comments: true };
        let p = rules.place(&beats(), origin(2, None), Selection::Manual(8), 0b0101, &[]);
        assert_eq!(p.iter().map(|p| (p.slot, p.ms)).collect::<Vec<_>>(), [(1, 1631), (3, 17631), (4, 35231), (5, 52831)]);
        assert_eq!(p[0].comment, "1.1Bars");
        assert_eq!(p[3].comment, "1.1Bars+24");
        assert!(rules.place(&beats()[..3], origin(2, None), Selection::Manual(8), 0, &[]).is_empty());
        assert!(rules.place(&beats(), 0, Selection::Manual(4), u16::MAX, &[]).is_empty());
    }

    #[test]
    fn manual_origin_and_memory_duplicate_window() {
        let rules = Rules { memory: true, limit: 4, first: false, comments: false };
        let times = beats();
        let first = origin(1, Some(7));
        let p = rules.place(&times, first, Selection::Manual(8), 0, &[times[39] + 5, times[71] + 6]);
        assert_eq!(p.iter().map(|p| p.ms).collect::<Vec<_>>(), [times[71], times[103], times[135]]);
        assert!(p.iter().all(|p| p.slot == -1 && p.comment.is_empty()));
        assert!(rules.place(&times, first, Selection::Manual(0), 0, &[]).is_empty());
    }

    #[test]
    fn memory_duplicates_at_the_track_start() {
        assert!(same_memory(0, 0));
        assert!(!same_memory(0, 1));
        assert!(!same_memory(4, 9));
        assert!(same_memory(5, 10));
        assert!(!same_memory(5, 11));
    }

    #[test]
    fn given_ranked_scores_keep_first_then_order_top_choices_by_time() {
        let rules = Rules { memory: false, limit: 4, first: true, comments: true };
        let times = beats();
        let ranked = [8, 5, 12, 24, 15, 0, 2].map(|i| times[i]);
        let p = rules.place(&times, 8, Selection::Ranked(&ranked), 0, &[]);
        assert_eq!(p.iter().map(|p| p.ms).collect::<Vec<_>>(), [times[8], times[5], times[12], times[24]]);
        assert!(p.iter().all(|p| p.comment == "CUE(Auto)"));
    }
}
