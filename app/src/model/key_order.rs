//! Prepare a sort value once per distinct spelling in the browser. The order of
//! labels is different from the key ID used for harmonic matching.
use super::{key_from_pitch, parse_key};
use std::cmp::Ordering;
use std::collections::HashMap;

/// Open Key starts at A minor / C major, seven places past Camelot's origin.
pub(super) fn open_key(number: i32, minor: bool) -> i32 {
    (number + 6) % 12 + if minor { 0 } else { 12 }
}

/// MusicKey's browser recogniser accepts a smaller vocabulary than the tag
/// editor. Free text such as "C major" remains sortable as a literal label.
pub(super) fn recognised(label: &str) -> i32 {
    if label.is_empty() || label.len() > 3 || !label.is_ascii() {
        return -1;
    }
    let b = label.as_bytes();
    if b[0].is_ascii_digit() {
        let (digits, mode) = label.split_at(label.len() - 1);
        let Ok(1..=12) = digits.parse::<i32>() else {
            return -1;
        };
        return match mode.as_bytes()[0].to_ascii_lowercase() {
            b'a' | b'b' => parse_key(label),
            b'm' | b'd' if b[0] != b'0' => parse_key(label),
            _ => -1,
        };
    }
    let pitch = match b[0].to_ascii_uppercase() {
        b'A' => 9,
        b'B' => 11,
        b'C' => 0,
        b'D' => 2,
        b'E' => 4,
        b'F' => 5,
        b'G' => 7,
        _ => return -1,
    };
    let minor = b.last().unwrap().eq_ignore_ascii_case(&b'm');
    let alteration = &b[1..b.len() - minor as usize];
    let semitone = match alteration {
        [] => pitch,
        [b'#'] if pitch != 11 && pitch != 4 => pitch + 1,
        [b'b' | b'B'] if pitch != 5 && !(pitch == 0 && minor) => (pitch + 11) % 12,
        _ => return -1,
    };
    key_from_pitch(semitone, minor)
}

fn priority(base: i32, label: &str) -> u8 {
    if base < 0 {
        return if label.is_empty() { 0 } else { 1 };
    }
    if label.is_empty() {
        return u8::MAX;
    }
    let k = recognised(label);
    // Unknown spellings have degree zero, with the major-mode flag.
    let same_mode = (base < 12) == ((0..12).contains(&k));
    let degree = k % 12 + 1;
    let origin = base % 12 + 1;
    if degree == origin {
        return if same_mode { 1 } else { 2 };
    }
    if same_mode && degree > 0 {
        if degree == origin % 12 + 1 {
            return 3;
        }
        if degree == (origin + 10) % 12 + 1 {
            return 4;
        }
    }
    let distance = (degree - origin).rem_euclid(12);
    4 + 2 * distance as u8 + (!same_mode) as u8
}

/// Both strings are ASCII and start with a digit. Compare each digit run
/// first by length (including any leading zero), then lexicographically.
fn natural(mut a: &[u8], mut b: &[u8]) -> Ordering {
    while !a.is_empty() && !b.is_empty() {
        if a[0].is_ascii_digit() && b[0].is_ascii_digit() {
            let na = a.iter().take_while(|x| x.is_ascii_digit()).count();
            let nb = b.iter().take_while(|x| x.is_ascii_digit()).count();
            let ord = na.cmp(&nb).then_with(|| a[..na].cmp(&b[..nb]));
            if ord != Ordering::Equal {
                return ord;
            }
            a = &a[na..];
            b = &b[nb..];
        } else {
            let ord = a[0].to_ascii_uppercase().cmp(&b[0].to_ascii_uppercase());
            if ord != Ordering::Equal {
                return ord;
            }
            a = &a[1..];
            b = &b[1..];
        }
    }
    a.len().cmp(&b.len())
}

#[cfg(target_os = "macos")]
mod locale {
    use std::ffi::{c_char, c_void};
    // System ICU, as used by macOS for Unicode collation. Open once for this
    // sort and own the returned object on the calling thread.
    #[link(name = "icucore")]
    extern "C" {
        fn ucol_open(locale: *const c_char, status: *mut i32) -> *mut c_void;
        fn ucol_close(c: *mut c_void);
        fn ucol_getSortKey(
            c: *const c_void,
            text: *const u16,
            len: i32,
            out: *mut u8,
            cap: i32,
        ) -> i32;
    }
    pub struct Collator(*mut c_void);
    impl Collator {
        pub fn new() -> Self {
            let mut status = 0;
            // SAFETY: the empty C string requests root collation. The process default
            // can be POSIX, which changes punctuation and case order. Negative codes are warnings.
            let ptr = unsafe { ucol_open(c"".as_ptr(), &mut status) };
            Self(if status <= 0 {
                ptr
            } else {
                std::ptr::null_mut()
            })
        }
        pub fn key(&self, s: &str) -> Vec<u8> {
            if self.0.is_null() {
                return super::fallback(s);
            }
            let utf16: Vec<_> = s.encode_utf16().collect();
            let Ok(len) = i32::try_from(utf16.len()) else {
                return super::fallback(s);
            };
            let mut out = vec![0; 48];
            loop {
                // SAFETY: both buffers have the indicated lengths and the
                // collator lives through the call. ICU returns bytes needed.
                let n = unsafe {
                    ucol_getSortKey(
                        self.0,
                        utf16.as_ptr(),
                        len,
                        out.as_mut_ptr(),
                        out.len() as i32,
                    )
                };
                if n <= 0 {
                    return super::fallback(s);
                }
                let fits = n as usize <= out.len();
                out.resize(n as usize, 0);
                if fits {
                    return out;
                }
            }
        }
    }
    impl Drop for Collator {
        fn drop(&mut self) {
            if !self.0.is_null() {
                // SAFETY: this is the sole owner of a successful ucol_open.
                unsafe { ucol_close(self.0) };
            }
        }
    }
}
fn fallback(s: &str) -> Vec<u8> {
    crate::smart::fold(s).into_bytes()
}
#[cfg(not(target_os = "macos"))]
mod locale {
    pub struct Collator;
    impl Collator {
        pub fn new() -> Self {
            Self
        }
        pub fn key(&self, s: &str) -> Vec<u8> {
            super::fallback(s)
        }
    }
}

pub(super) struct Column {
    base: i32,
    locale: locale::Collator,
}

pub(super) struct Label {
    rank: u8,
    numeric: bool,
    text: String,
    collation: Vec<u8>,
}

impl Column {
    pub(super) fn new(source: &str) -> Self {
        Self {
            base: recognised(source),
            locale: locale::Collator::new(),
        }
    }
    pub(super) fn prepare(&self, text: String) -> Label {
        let numeric = text.as_bytes().first().is_some_and(u8::is_ascii_digit) && text.is_ascii();
        Label {
            rank: priority(self.base, &text),
            numeric,
            collation: self.locale.key(&text),
            text,
        }
    }
}

impl Label {
    pub(super) fn cmp(&self, other: &Self) -> Ordering {
        self.rank.cmp(&other.rank).then_with(|| {
            if self.numeric && other.numeric {
                natural(self.text.as_bytes(), other.text.as_bytes())
            } else {
                self.collation.cmp(&other.collation)
            }
        })
    }
}

pub(crate) fn sort(ids: &mut [i64], asc: bool, source: &str, label: impl Fn(i64) -> String) {
    if ids.len() < 2 {
        return;
    }
    let column = Column::new(source);
    let mut labels = HashMap::<String, usize>::new();
    let mut keys = Vec::new();
    let rows: Vec<_> = ids
        .iter()
        .map(|&id| {
            let text = label(id);
            let index = if let Some(&index) = labels.get(&text) {
                index
            } else {
                let n = keys.len();
                labels.insert(text.clone(), n);
                keys.push(column.prepare(text));
                n
            };
            (id, index)
        })
        .collect();
    // Most collections have only a few dozen spellings. Order those once
    // and distribute the rows in a single stable pass, preserving playlist
    // order even for distinct labels which compare equal (e.g. 2b and 2B).
    let mut sorted: Vec<_> = (0..keys.len()).collect();
    sorted.sort_by(|&a, &b| {
        let cmp = keys[a].cmp(&keys[b]);
        if asc {
            cmp
        } else {
            cmp.reverse()
        }
    });
    let mut rank = vec![0; keys.len()];
    for ab in sorted.windows(2) {
        let (a, b) = (ab[0], ab[1]);
        rank[b] = rank[a] + usize::from(keys[a].cmp(&keys[b]) != Ordering::Equal);
    }
    let mut offsets = vec![0; keys.len() + 1];
    for &(_, i) in &rows {
        offsets[rank[i] + 1] += 1;
    }
    for i in 1..offsets.len() {
        offsets[i] += offsets[i - 1];
    }
    for (id, i) in rows {
        let dst = &mut offsets[rank[i]];
        ids[*dst] = id;
        *dst += 1;
    }
}
