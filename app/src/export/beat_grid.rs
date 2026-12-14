//! One grid reader for a rekordbox library sync and a Device Library import.
use super::anlz;
use crate::model::BeatGrid;
use std::io::{BufReader, Read};
use std::path::Path;

/// At library sync we need two small sections, often on opposite sides of a
/// long waveform. Skip past the waveform without allocating or reading it.
fn section(path: &Path, tag: &[u8; 4]) -> Option<Vec<u8>> {
    let file = std::fs::File::open(path).ok()?;
    let len = file.metadata().ok()?.len();
    let mut reader = BufReader::new(file);
    let mut header = [0; 12];
    reader.read_exact(&mut header).ok()?;
    let sizes = |h: &[u8; 12]| {
        (
            u32::from_be_bytes(h[4..8].try_into().unwrap()),
            u32::from_be_bytes(h[8..12].try_into().unwrap()),
        )
    };
    let (start, total) = sizes(&header);
    if &header[0..4] != b"PMAI" || start != 28 || u64::from(total) != len || total < start {
        return None;
    }
    reader.seek_relative(i64::from(start - 12)).ok()?;
    let mut left = total - start;
    while left >= 12 {
        reader.read_exact(&mut header).ok()?;
        let (head, size) = sizes(&header);
        if head < 12 || head > size || size > left {
            return None;
        }
        if &header[0..4] == tag {
            // Even a full day at 400 BPM needs less than 5 MiB of PQTZ.
            if size > 8 * 1024 * 1024 {
                return None;
            }
            let mut section = vec![0; size as usize];
            section[..12].copy_from_slice(&header);
            reader.read_exact(&mut section[12..]).ok()?;
            return Some(section);
        }
        reader.seek_relative(i64::from(size - 12)).ok()?;
        left -= size;
    }
    None
}

pub fn read(dat: &Path) -> Option<BeatGrid> {
    let grid = section(dat, b"PQTZ")?;
    let parts = section(&dat.with_extension("EXT"), b"PQT2");
    decode(&grid, parts.as_deref())
}

/// The device importer already has both validated files for the cues.
pub(crate) fn from_sections(
    dat: &[(String, Vec<u8>)],
    ext: &[(String, Vec<u8>)],
) -> Option<BeatGrid> {
    let grid = dat.iter().find(|(tag, _)| tag == "PQTZ")?;
    let parts = ext.iter().find(|(tag, _)| tag == "PQT2");
    decode(&grid.1, parts.map(|(_, bytes)| bytes.as_slice()))
}

fn decode(grid: &[u8], parts: Option<&[u8]>) -> Option<BeatGrid> {
    let entries = anlz::pqtz_entries(grid);
    if entries.is_empty() {
        return None;
    }
    // Never splice another analysis pass's fractions into this grid.
    let full = parts.filter(|s| anlz::pqt2_matches(&entries, s));
    let fractions = full.map(anlz::pqt2_fractions).unwrap_or_default();
    // A manual edit may clear the extended beat list while retaining
    // the selected bar origin in a 56-byte PQT2 header.
    let offset_only = parts.filter(|s| anlz::offset_only(s));
    let origin = full.or(offset_only).and_then(|s| {
        let offset = u32::from_be_bytes(s[48..52].try_into().ok()?);
        (offset as usize)
            .checked_sub(1)
            .filter(|&i| i < entries.len())
    });
    // A grid shift or doubling near the end can clamp several beats to
    // the final time. Do not drop the entire import on that terminal plateau.
    let end_ms = entries.last()?.2;
    let end_us = u64::from(end_ms) * 1000 + u64::from(fractions.last().copied().unwrap_or(0));
    let mut listed = Vec::with_capacity(entries.len());
    for (i, (beat, tempo, ms)) in entries.into_iter().enumerate() {
        if !(1..=4).contains(&beat) || tempo == 0 {
            return None;
        }
        let us = u64::from(ms) * 1000 + u64::from(fractions.get(i).copied().unwrap_or(0));
        let time = us as f64 / 1e6;
        let bpm = f64::from(tempo) / 100.0;
        if let Some((last, _, _)) = listed.last() {
            if *last > time || (*last == time && us != end_us) {
                return None;
            }
        }
        listed.push((time, bpm, beat as u8));
    }
    let mut g = BeatGrid::from_timed_beats(listed);
    g.bar_origin = origin;
    Some(g)
}

/// Before precise imports, the library held only whole-millisecond tempo
/// anchors. Only upgrade a previously synced track that still matches that
/// exact projection. Never replace a locally edited grid on a close match.
fn is_old_import(local: &BeatGrid, source: &BeatGrid) -> bool {
    if local.bar_origin.is_some() || !local.listed.is_empty() || local.listed_for != 0 {
        return false;
    }
    let Some(list) = source.current_list() else {
        return false;
    };
    let mut old = local.anchors.iter();
    let mut last_bpm = None;
    for &(time, bpm, beat) in list {
        if last_bpm != Some(bpm) {
            let Some(a) = old.next() else { return false };
            if a.time != f64::from(anlz::ms(time)) / 1000.0 || a.bpm != bpm || a.beat != beat {
                return false;
            }
            last_bpm = Some(bpm);
        }
    }
    old.next().is_none()
}

/// First sync only fills a missing grid. On later syncs an unchanged source
/// can restore omitted precision, but only on an untouched old import.
pub(crate) fn should_sync(
    local: Option<&BeatGrid>,
    source: &BeatGrid,
    known: bool,
    changed: bool,
    locked: bool,
) -> bool {
    if locked {
        return false;
    }
    match local {
        None => true,
        Some(old) => known && (changed || is_old_import(old, source)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::{Beat, GridAnchor, Waveform};

    fn files() -> anlz::AnlzFiles {
        let beats = [
            (0.004005, 2, 120.),
            (0.504471, 3, 120.),
            (1.004111, 1, 123.4),
            (1.490123, 2, 123.4),
        ]
        .into_iter()
        .enumerate()
        .map(|(index, (time, beat, bpm))| Beat {
            index,
            time,
            beat,
            bpm,
        })
        .collect::<Vec<_>>();
        anlz::build(
            "/Contents/test.wav",
            &beats,
            &Waveform::default(),
            &[],
            0,
            44_100,
        )
    }

    #[test]
    fn restore_precision_only_on_an_untouched_unlocked_import() {
        let files = files();
        let source = from_sections(
            &anlz::section_list(&files.dat),
            &anlz::section_list(&files.ext),
        )
        .unwrap();
        let mut old = BeatGrid::constant(0.004, 120., 2);
        old.anchors.push(GridAnchor {
            time: 1.004,
            bpm: 123.4,
            beat: 1,
        });
        let take = |old: Option<&BeatGrid>, known, changed, locked| {
            should_sync(old, &source, known, changed, locked)
        };
        assert!(take(None, false, false, false));
        assert!(take(Some(&old), true, false, false));
        assert!(!take(Some(&old), false, false, false));
        assert!(!take(Some(&source), true, false, false));
        assert!(!take(Some(&old), true, false, true));
        assert!(!take(Some(&old), true, true, true));
        let mut edit = old.clone();
        edit.anchors[1].time += 0.000001;
        assert!(!take(Some(&edit), true, false, false));
        assert!(take(Some(&edit), true, true, false));
        edit.anchors = old.anchors.clone();
        edit.listed = source.listed.clone();
        assert!(!take(Some(&edit), true, false, false));
    }

    #[test]
    fn stale_or_invalid_extended_grid_cannot_move_beats() {
        let files = files();
        let dir = tempfile::tempdir().unwrap();
        let dat = dir.path().join("ANLZ0000.DAT");
        let ext = dat.with_extension("EXT");
        std::fs::write(&dat, &files.dat).unwrap();
        let basic = read(&dat).unwrap();
        assert_eq!(basic.listed[1], (0.504, 120., 3));
        std::fs::write(&ext, &files.ext).unwrap();
        let full = read(&dat).unwrap();
        assert_eq!(full.listed[1], (0.504471, 120., 3));
        let off = files.ext.windows(4).position(|w| w == b"PQT2").unwrap();
        // Wrong count, endpoints, checksum or an out-of-range fraction.
        for i in [40, 30, 39, 46, 56] {
            let mut damaged = files.ext.clone();
            damaged[off + i] ^= 0x80;
            std::fs::write(&ext, &damaged).unwrap();
            assert_eq!(read(&dat).unwrap().listed, basic.listed);
        }
        let mut malformed = files.dat;
        let i = malformed.windows(4).position(|w| w == b"PQTZ").unwrap();
        malformed[i + 20..i + 24].fill(0xff);
        std::fs::write(&dat, &malformed).unwrap();
        assert!(read(&dat).is_none());
        malformed.truncate(i + 8);
        std::fs::write(&dat, &malformed).unwrap();
        assert!(read(&dat).is_none());
    }

    #[test]
    fn a_terminal_plateau_is_valid_but_repeated_interior_beats_are_not() {
        let files = files();
        let dat = anlz::section_list(&files.dat);
        let mut raw = dat.iter().find(|(tag, _)| tag == "PQTZ").unwrap().1.clone();
        raw.copy_within(44..48, 52);
        let g = decode(&raw, None).unwrap();
        assert_eq!(g.listed.len(), 4);
        assert_eq!(g.listed[2].0, g.listed[3].0);
        let json = crate::db::grid::encode(&g).unwrap();
        assert_eq!(crate::db::grid::decode(&json).unwrap().listed, g.listed);
        raw.copy_within(28..32, 36);
        assert!(decode(&raw, None).is_none());
    }

    #[test]
    fn invalid_origin_does_not_destroy_verified_fractional_times() {
        let files = files();
        let dat = anlz::section_list(&files.dat);
        let mut ext = anlz::section_list(&files.ext);
        let section = ext.iter_mut().find(|(t, _)| t == "PQT2").unwrap();
        section.1[48..52].copy_from_slice(&u32::MAX.to_be_bytes());
        let g = from_sections(&dat, &ext).unwrap();
        assert_eq!(g.bar_origin, None);
        assert_eq!(g.listed[1].0, 0.504471);
    }

    #[test]
    fn an_offset_only_header_retains_the_bar_origin_without_inventing_fractions() {
        let files = files();
        let dat = anlz::section_list(&files.dat);
        let mut header = anlz::pqt2(&[], &[]);
        header[48..52].copy_from_slice(&3u32.to_be_bytes());
        let mut ext = vec![("PQT2".to_string(), header)];
        let g = from_sections(&dat, &ext).unwrap();
        assert_eq!(g.bar_origin, Some(2));
        assert_eq!(g.listed[2], (1.004, 123.4, 1));
        ext[0].1[48..52].copy_from_slice(&4000u32.to_be_bytes());
        assert_eq!(from_sections(&dat, &ext).unwrap().bar_origin, None);
    }
}
