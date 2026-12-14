//! Field-by-field comparisons using locally generated key labels and a private reference file.
use super::*;
use std::cmp::Ordering;
use std::collections::HashMap;

fn reference() -> (Vec<String>, Vec<u16>, Vec<String>) {
    let data = std::fs::read_to_string(
        std::env::var_os("PREPDECK_KEY_ORDER").expect("Set PREPDECK_KEY_ORDER"),
    )
    .unwrap();
    let mut lines = data.lines();
    let n = lines.next().unwrap().parse::<usize>().unwrap();
    assert!(n >= 25);
    let (codes, labels) = lines
        .by_ref()
        .take(n)
        .map(|s| {
            let (code, label) = s.split_once('\t').unwrap();
            (code.parse::<u16>().unwrap(), label.to_owned())
        })
        .unzip();
    let rows: Vec<_> = lines.map(str::to_owned).collect();
    assert_eq!(rows.len(), n * 26);
    assert!(rows.iter().all(|r| r.len() == n));
    (labels, codes, rows)
}

fn code(k: i32) -> u16 {
    if k < 0 {
        256
    } else {
        1 + (k % 12) as u16 + if k >= 12 { 256 } else { 0 }
    }
}

#[test]
#[ignore = "requires a local key sort comparison"]
fn compare_key_column_with_reference() {
    let (labels, codes, rows) = reference();
    let n = labels.len();
    let bad_codes: Vec<_> = labels
        .iter()
        .zip(codes)
        .filter(|(s, k)| code(key_order::recognised(s)) != *k)
        .map(|(s, _)| s.as_str())
        .collect();
    let mut wrong = [0usize; 26];
    for (r, matrix) in rows.chunks_exact(n).enumerate() {
        let base = &labels[if r == 25 { n - 1 } else { r }];
        let column = key_order::Column::new(base);
        let keys: Vec<_> = labels.iter().cloned().map(|s| column.prepare(s)).collect();
        for (i, row) in matrix.iter().enumerate() {
            for (j, expected) in row.bytes().enumerate() {
                let actual = match keys[i].cmp(&keys[j]) {
                    Ordering::Less => b'<',
                    Ordering::Greater => b'>',
                    Ordering::Equal => b'=',
                };
                if actual != expected {
                    if wrong[r] < 4 && r < 2 {
                        eprintln!(
                            "{base:?} {:?} {:?} wanted {} got {}",
                            labels[i], labels[j], expected as char, actual as char
                        );
                    }
                    wrong[r] += 1;
                }
            }
        }
    }
    eprintln!(
        "{} labels, {} comparisons, wrong counts {wrong:?}, mismatched key codes {bad_codes:?}",
        n,
        n * n * 26
    );
    assert_eq!(wrong, [0; 26]);
    assert!(bad_codes.is_empty());
}

#[test]
fn imported_open_key_is_offset_from_camelot() {
    for i in 1..=12 {
        let n = (i + 6) % 12 + 1;
        assert_eq!(parse_key(&format!("{i}m")), parse_key(&format!("{n}A")));
        assert_eq!(parse_key(&format!("{i}d")), parse_key(&format!("{n}B")));
    }
    assert_eq!(parse_key("1m"), parse_key("Am"));
    assert_eq!(parse_key("1d"), parse_key("C"));
}

#[test]
#[ignore = "synthetic browser sort timing"]
fn measure_key_column_sort() {
    let n = 100_000i64;
    let mut seed = 2u32;
    let tracks: HashMap<_, _> = (1..=n)
        .map(|id| {
            seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
            let k = ((seed >> 10) % 25) as i32 - 1;
            let t = Track {
                id,
                key: k,
                key_text: if seed & 4 != 0 {
                    key_alnum(k)
                } else {
                    String::new()
                },
                ..Default::default()
            };
            (id, t)
        })
        .collect();
    let mut runs = Vec::new();
    for _ in 0..6 {
        let mut v: Vec<_> = (1..=n).collect();
        let start = std::time::Instant::now();
        key_order::sort(&mut v, true, "", |id| tracks[&id].key_label(false));
        runs.push(start.elapsed().as_micros());
        assert_eq!(v.len(), n as usize);
        std::hint::black_box(v);
    }
    runs.sort();
    eprintln!("Key column, {n} mixed rows, microseconds {runs:?}");
}

#[test]
fn imported_open_key_correction_is_idempotent_and_preserves_protected_keys() {
    for number in 1..=12 {
        for (suffix, offset) in [("m", 0), ("D", 12)] {
            let before = number - 1 + offset;
            let text = format!("{number}{suffix}");
            let mut t = Track {
                key: before,
                key_text: text.clone(),
                ..Default::default()
            };
            t.key_manual = true;
            t.correct_open_key();
            assert_eq!(t.key, before);
            t.key_manual = false;
            t.grid_locked = true;
            t.correct_open_key();
            assert_eq!(t.key, before);
            t.grid_locked = false;
            t.correct_open_key();
            t.correct_open_key();
            assert_eq!(t.key, parse_key(&text));
            assert_eq!(t.key_text, text);
            t.key = -1;
            t.correct_open_key();
            assert_eq!(t.key, -1);
        }
    }
    for text in ["2m", "1A", "A♭m", "1 major", "D", "1d"] {
        let mut t = Track {
            key: 0,
            key_text: text.to_owned(),
            ..Default::default()
        };
        t.correct_open_key();
        assert_eq!(t.key, 0, "{text}");
    }
}

#[test]
fn related_key_wraps_both_ways_and_keeps_equal_labels_stable() {
    let text = ["12B", "2A", "1B", "1A", "1b", "", "2B", "11B"];
    let mut rows = [0, 1, 2, 3, 4, 5, 6, 7];
    let label = |i: i64| text[i as usize].to_string();
    key_order::sort(&mut rows, true, "1B", label);
    assert_eq!(rows, [2, 4, 3, 6, 0, 1, 7, 5]);
    key_order::sort(&mut rows, false, "1B", label);
    assert_eq!(rows, [5, 7, 1, 0, 6, 3, 2, 4]);
    key_order::sort(&mut rows, true, "12B", label);
    assert_eq!(&rows[..4], [0, 2, 4, 7]);
    key_order::sort(&mut rows, true, "?", label);
    assert_eq!(rows, [5, 3, 2, 4, 1, 6, 7, 0]);
}
