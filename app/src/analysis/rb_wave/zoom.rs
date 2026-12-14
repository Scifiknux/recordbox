//! The enlarged waveform uses millisecond filter peaks, independently of
//! the 150 Hz player files. Traced in WaveZoom::readWaveZoom and
//! WaveView::create3BandsWaveInfo. Keep this data only for loaded decks.

use super::{filter, overview, preview_bytes, source, Envelope};
use crate::audio::Decoded;
use std::f64::consts::PI;

mod tiles;
pub(crate) use tiles::Style;

/// WidgetPlayerDJ::operateWaveViewInitialize selects horizontal 0x124 /
/// 0x144 and vertical 0x224 / 0x244. Their two margins are 9 and 15 pt
/// per side. Half waveforms (1 and 3) keep only one 8 pt margin.
pub(crate) fn performance_span(across: f32, vertical: bool, half: bool) -> f32 {
    let margin = if half {
        8.
    } else if vertical {
        30.
    } else {
        18.
    };
    (across - margin).max(1.)
}

pub(crate) struct Zoom {
    bands: Vec<[i16; 3]>,
    pub(crate) tile_samples: usize,
    pub(crate) colour: Vec<[i16; 5]>,
    pub(crate) blue: Vec<[i16; 5]>,
    pub(crate) whole: Vec<[u8; 3]>,
    pub(crate) rgb: Vec<[u8; 6]>,
    gain: [f32; 3],
    tiles: tiles::Cache,
}

impl Zoom {
    pub(crate) fn compute(audio: &Decoded) -> Option<Self> {
        let converted = crate::analysis::rb_reader::for_analysis(audio);
        let (pcm, sr, n) = source(converted.as_ref().unwrap_or(audio), false)?;
        let levels = filter::<true>(pcm, sr, n);
        let (whole, scale) = overview(&levels.bands);
        Some(Self {
            tile_samples: (n * TILE_MS).div_ceil(levels.bands.len()),
            bands: levels.bands,
            colour: levels.colour,
            blue: levels.blue,
            rgb: preview_bytes(&levels.preview),
            whole,
            gain: scale.map(|g| g as f32 * 0.01),
            tiles: Default::default(),
        })
    }

    pub(crate) fn len(&self) -> usize {
        self.bands.len()
    }

    pub(crate) fn reader(&self, gain: Option<[u16; 3]>) -> Reader<'_> {
        Reader {
            bands: &self.bands,
            state: Default::default(),
            gain: gain
                .map(|g| g.map(|v| v as f32 * 0.01))
                .unwrap_or(self.gain),
        }
    }
}

/// WaveViewPrepare splits the timeline into fixed-duration images.
pub(crate) const TILE_MS: usize = 256;

pub(crate) struct Reader<'a> {
    bands: &'a [[i16; 3]],
    state: [Envelope; 3],
    gain: [f32; 3],
}

impl Reader<'_> {
    fn raw(&mut self, first: usize, end: usize) -> [f32; 3] {
        std::array::from_fn(|k| {
            self.state[k].at(
                self.bands,
                first.saturating_sub(300 - 100 * k),
                end,
                k,
                [0.99, 0.98, 0.97][k],
            ) as f32
        })
    }

    // Samples under one screen column in ascending time order.
    // Several columns can cover the same tick.
    pub(crate) fn column(&mut self, first: usize, end: usize) -> [f32; 3] {
        let n = self.bands.len();
        let first = first.min(n - 1);
        let end = end.clamp(first + 1, n);
        let [lo, mid, hi] = self.raw(first, end);
        [
            lo * self.gain[0] / 32768.,
            mid * self.gain[1] / 32768.,
            (0.5 - 0.5 * ((hi / 32768.) as f64 * PI).cos()) as f32 * self.gain[2],
        ]
    }
}

/// Back to front. The outer colour is the tallest band, then a colour
/// shared by the two taller bands, then the three-way overlap. The
/// priority of equal-height layers also affects narrow quiet columns.
pub(crate) fn layers(bands: [f32; 3], full: f32, half: bool) -> [(f32, [u8; 3]); 3] {
    let mut h = bands.map(|v| v.clamp(0., 1.) * full);
    for value in &mut h {
        if *value < 1. {
            *value = if half { 1. } else { *value + 1. };
        }
    }
    let [l, m, t] = h;
    let (first, second, last) = if l <= m && l <= t {
        if m >= t {
            (1, 2, 0)
        } else {
            (2, 1, 0)
        }
    } else if m <= t {
        if l > t {
            (0, 2, 1)
        } else {
            (2, 0, 1)
        }
    } else if l > m {
        (0, 1, 2)
    } else {
        (1, 0, 2)
    };
    const SINGLE: [[u8; 3]; 3] = [[0, 85, 225], [255, 166, 0], [255, 255, 255]];
    const PAIR: [[u8; 3]; 3] = [[255, 240, 215], [210, 220, 250], [180, 105, 10]];
    [
        (h[first], SINGLE[first]),
        (h[second], PAIR[last]),
        (h[last], [245, 235, 215]),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn full_height_survives_the_four_deck_layout() {
        assert_eq!(performance_span(48., false, false), 30.);
        assert_eq!(performance_span(69., false, false), 51.);
        assert_eq!(performance_span(124., true, false), 94.);
        assert_eq!(performance_span(62., true, false), 32.);
        assert_eq!(performance_span(48., false, true), 40.);
    }

    #[test]
    fn player_peaks_keep_float_precision_and_zero_fill_the_first_block() {
        // Unlike the signed audio analyser there is no 32768/32767 gain.
        // A one-sample tail must not repeat the preceding loud window.
        let mut samples = vec![0.875; 2 * 50];
        samples[96..98].fill(-0.25);
        let audio = Decoded {
            sr: 48000,
            samples,
            raw_frames: 50,
            damaged: 0,
            truncated: false,
        };
        let zoom = Zoom::compute(&audio).unwrap();
        assert_eq!(zoom.len(), 2);
        assert_eq!(&zoom.colour[0][..2], &[28672, 28672]);
        // Independent float-reader capture, 50 frames at 48 kHz. Zeros
        // raise the maximum to 0 without repeating the preceding 0.875.
        assert_eq!(zoom.blue[1], [0, -8192, 1455, 8758, 25414]);
        assert_eq!(zoom.colour[1], [0, -8192, 4239, 6275, 32069]);
        assert_eq!(zoom.bands[1], [19731, 2372, 5210]);
        // Opposite signs, less than 0.001 apart in magnitude before
        // quantisation and more than 0.001 apart after truncation.
        let a = 0.5f32;
        let b = -(a - 0.000999);
        assert_eq!(super::super::mix::<true>(a, b), 0.5);
        assert!(super::super::mix::<false>(a, b) < 0.001);
    }

    #[test]
    fn player_last_column_uses_only_the_same_tracks_previous_block() {
        for (sr, block) in [(44100, 22932), (48000, 24576)] {
            let mut audio = Decoded {
                sr,
                samples: vec![0.; (block + 2) * 2],
                raw_frames: block + 2,
                damaged: 0,
                truncated: false,
            };
            // First frame is replaced. The next sample in the old block
            // still contributes to the displayed column, never the audio.
            audio.samples[0..2].fill(0.875);
            audio.samples[2..4].fill(0.5);
            audio.samples[2 * block..2 * block + 2].fill(-0.25);
            let zoom = Zoom::compute(&audio).unwrap();
            assert_eq!(&zoom.blue.last().unwrap()[..2], &[16384, -8192]);
            assert_eq!(audio.samples[2 * block], -0.25);
            audio.samples.fill(0.);
            let silence = Zoom::compute(&audio).unwrap();
            assert_eq!(silence.colour.last(), Some(&[0; 5]));
            assert_eq!(silence.bands.last(), Some(&[0; 3]));
        }
    }

    #[test]
    fn fractional_last_millisecond_can_leave_two_unfinished_columns() {
        let block = 22932;
        let frames = block + 45;
        let mut audio = Decoded {
            sr: 44100,
            samples: vec![0.; frames * 2],
            raw_frames: frames,
            damaged: 0,
            truncated: false,
        };
        // Only the first 44 frames in the new block reach the player.
        // Frame 44 and the following column retain distinct older peaks.
        for (frame, value) in [(44, 0.5), (45, -0.75), (block, -0.25), (block + 44, 0.875)] {
            audio.samples[2 * frame..2 * frame + 2].fill(value);
        }
        let zoom = Zoom::compute(&audio).unwrap();
        assert_eq!(zoom.len(), 522);
        assert_eq!(&zoom.blue[520][..2], &[16384, -8192]);
        assert_eq!(&zoom.blue[521][..2], &[0, -24576]);
        assert_eq!(zoom.blue[521], zoom.blue[1]);
        assert_eq!(zoom.colour[521], zoom.colour[1]);
        assert_eq!(zoom.bands[521], zoom.bands[1]);
    }

    #[test]
    #[ignore = "floating-point player readings from the private 7.2.19 comparison"]
    fn player_peaks_against_original() {
        let data = std::fs::read(std::env::var("PREPDECK_PLAYER_ORACLE").unwrap()).unwrap();
        let mut remaining = &data[..];
        let mut take = |len| {
            let (chunk, rest) = remaining.split_at(len);
            remaining = rest;
            chunk
        };
        let mut complete = 0;
        let mut tails = 0;
        for case in 0..80 {
            let [sr, n, ms, pattern] =
                std::array::from_fn(|_| u32::from_le_bytes(take(4).try_into().unwrap()) as usize);
            assert_eq!(sr, [44100, 48000][case / 40]);
            assert_eq!(pattern, case % 40);
            let audio = Decoded {
                sr: sr as u32,
                samples: take(n * 8)
                    .chunks_exact(4)
                    .map(|s| f32::from_le_bytes(s.try_into().unwrap()))
                    .collect(),
                raw_frames: n,
                damaged: 0,
                truncated: false,
            };
            let zoom = Zoom::compute(&audio).unwrap();
            assert_eq!(zoom.len(), ms);
            for mode in 0..3 {
                for i in 0..ms {
                    let [hi, lo, _, a, b, c] =
                        std::array::from_fn(|_| i16::from_le_bytes(take(2).try_into().unwrap()));
                    let expected = [hi, lo, a, b, c];
                    let actual = match mode {
                        0 => zoom.blue[i],
                        1 => zoom.colour[i],
                        _ => {
                            let [a, b, c] = zoom.bands[i];
                            [zoom.blue[i][0], zoom.blue[i][1], a, b, c]
                        }
                    };
                    assert_eq!(actual, expected, "case {case}, mode {mode}, ms {i}");
                    if (i + 1) * sr <= (n - 1) * 1000 {
                        complete += 1;
                    } else {
                        assert!(ms - i <= 2);
                        tails += 1;
                    }
                }
            }
        }
        assert!(remaining.is_empty());
        assert_eq!((complete, tails), (289671, 267));
        eprintln!("80 signals, {complete} complete windows, {tails} short windows matched");
    }

    #[test]
    fn strong_middle_band_does_not_cover_quieter_bass() {
        assert_eq!(
            layers([0.5, 0.75, 0.25], 80., false),
            [
                (60., [255, 166, 0]),
                (40., [180, 105, 10]),
                (20., [245, 235, 215])
            ]
        );
        assert_eq!(layers([0., 0., 0.], 80., false).map(|(h, _)| h), [1.; 3]);
        assert_eq!(
            layers([0., 0.25, 0.75], 80., true),
            [
                (60., [255, 255, 255]),
                (20., [255, 240, 215]),
                (1., [245, 235, 215])
            ]
        );
    }

    #[test]
    #[ignore = "drawn columns from the private 7.2.19 comparison"]
    fn zoom_against_original() {
        let file = std::fs::read(std::env::var("PREPDECK_ZOOM_ORACLE").unwrap()).unwrap();
        let mut remaining = &file[..];
        let mut take = |len| {
            let (chunk, rest) = remaining.split_at(len);
            remaining = rest;
            chunk
        };
        let mut cols = 0;
        let mut max_err = 0f32;
        let mut colour_errors = 0;
        for case in 0..224 {
            let [w, n, height, kind] =
                std::array::from_fn(|_| u32::from_le_bytes(take(4).try_into().unwrap()) as usize);
            let gain = std::array::from_fn(|_| {
                u16::from_le_bytes(take(2).try_into().unwrap()) as f32 * 0.01
            });
            let bands: Vec<_> = (0..n)
                .map(|_| std::array::from_fn(|_| i16::from_le_bytes(take(2).try_into().unwrap())))
                .collect();
            let mut reader = Reader {
                bands: &bands,
                state: Default::default(),
                gain,
            };
            let first = w / 2 - w * (n / 2) / n;
            let full = match kind {
                0 => height as f32 - 42.,
                0x124 | 0x144 => performance_span(height as f32, false, false),
                0x224 | 0x244 => performance_span(height as f32, true, false),
                1 | 3 => performance_span(height as f32, false, true),
                _ => unreachable!(),
            };
            for i in 0..w - first {
                let (a, b) = super::super::span(i, n, w);
                let expected: [f32; 3] =
                    std::array::from_fn(|_| f32::from_le_bytes(take(4).try_into().unwrap()));
                let actual = reader.column(a, b);
                let raw = reader.raw(a, b);
                assert_eq!(raw, expected, "case {case}, col {i}/{w}, {a}..{b}");
                for (h, c) in layers(actual, full, matches!(kind, 1 | 3)) {
                    let target = f32::from_le_bytes(take(4).try_into().unwrap());
                    let colour = take(3);
                    max_err = max_err.max((h - target).abs());
                    if (h - target).abs() > 0.0001 {
                        panic!("case {case}, col {i}/{w} {actual:?}: {h} vs {target}");
                    }
                    if colour != c {
                        if colour_errors < 5 {
                            eprintln!("case {case}, col {i}/{w} {actual:?}: {c:?} vs {colour:?}");
                        }
                        colour_errors += 1;
                    }
                }
                cols += 1;
            }
        }
        assert!(remaining.is_empty());
        eprintln!("224 views, {cols} columns, maximum span delta {max_err}, {colour_errors} colour errors");
        assert_eq!(colour_errors, 0);
    }
}
