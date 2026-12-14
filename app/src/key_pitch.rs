//! Optional pitch check for Enhanced key analysis. Compute one wider
//! spectrum, use the same classifier at each semitone, then undo the
//! transpositions before averaging its probabilities. No new weights.
use super::{front, pick, Ensemble, NnKey, N_KEYS};
use crate::model::{key_from_pitch, key_to_pitch};

fn transpose(key: usize, shift: i32) -> usize {
    let (pc, minor) = key_to_pitch(key as i32);
    key_from_pitch((pc + shift).rem_euclid(12), minor) as usize
}

fn accumulate(total: &mut [f64; N_KEYS], observed: &[f64; N_KEYS], shift: i32) {
    for (i, sum) in total.iter_mut().enumerate() {
        *sum += observed[transpose(i, shift)];
    }
}

pub(super) fn detect(net: &Ensemble, mono: Vec<f32>) -> Option<NnKey> {
    let (spectrum, frames) = front::pitch_spectrogram(mono)?;
    if frames < 8 {
        return None;
    }
    let count = front::N_BINS * frames;
    let mut buffer = Vec::with_capacity(count);
    let mut total = [0.; N_KEYS];
    let mut center = None;
    for shift in -5..=6 {
        // Raising pitch moves a lower input bin up. Two bins per semitone.
        let offset = (front::PITCH_MARGIN as i32 - 2 * shift) as usize * frames;
        let window = &spectrum[offset..offset + count];
        let input = if shift == 0 {
            window
        } else {
            // Undo log1p, correct for the square root of the filter length,
            // then return to the log domain expected by MusicalKeyCNN.
            let scale = 2f32.powf(-shift as f32 / 24.);
            buffer.clear();
            buffer.extend(window.iter().map(|v| (v.exp_m1() * scale).ln_1p()));
            &buffer
        };
        let observed = net.probabilities(input, frames)?;
        if !observed.iter().all(|v| v.is_finite()) {
            return None;
        }
        if shift == 0 {
            center = Some(pick(&observed));
        }
        accumulate(&mut total, &observed, shift);
    }
    let checked = pick(&total.map(|v| v / 12.0));
    let mut single = center?;
    single.pitch = Some((checked.key, checked.conf));
    Some(single)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_root_and_mode_returns_to_the_original_key() {
        for k in 0..N_KEYS {
            let mut scores = [0.; N_KEYS];
            for shift in -5..=6 {
                let mut observations = [0.; N_KEYS];
                // A semitone up moves seven places on either Camelot wheel.
                let cell = (k as i32 % 12 + 7 * shift).rem_euclid(12) as usize + 12 * (k / 12);
                observations[cell] = 1.;
                accumulate(&mut scores, &observations, shift);
            }
            assert_eq!(scores[k], 12.);
            assert_eq!(scores.iter().sum::<f64>(), 12.);
        }
    }

    #[test]
    fn pooling_before_activation_preserves_the_output() {
        use super::super::{conv_elu, Conv};
        let signal = |n: usize| (0..n).map(|i| (i as f32 * 0.177).sin()).collect::<Vec<_>>();
        // The first real pooling layer has 55 columns per tile. Exercise a
        // split pair and its adjacent lengths, including single-column tails.
        for (h, w, k, cin) in [
            (5, 11, 1, 2), (7, 4, 3, 2), (6, 3, 5, 2), (105, 651, 3, 2), (52, 1, 5, 2),
            (105, 55, 3, 20), (105, 56, 3, 20), (105, 111, 3, 20), (105, 166, 3, 20),
        ] {
            let conv = Conv {
                cin,
                cout: 3,
                k,
                w: signal(3 * cin * k * k),
                b: vec![0.1, -0.2, -0.03],
            };
            let x = signal(cin * h * w);
            let full = conv_elu(&conv, &x, h, w, false);
            let pooled = conv_elu(&conv, &x, h, w, true);
            let mut want = Vec::new();
            for c in 0..conv.cout {
                for y in 0..h / 2 {
                    for t in 0..w / 2 {
                        let i = (c * h + 2 * y) * w + 2 * t;
                        want.push(
                            full[i]
                                .max(full[i + 1])
                                .max(full[i + w])
                                .max(full[i + w + 1]),
                        );
                    }
                }
            }
            assert!(pooled == want, "changed values at {h}x{w}, filter {k}");
        }
    }

    #[test]
    fn the_center_of_the_wider_analysis_is_unchanged() {
        for frames in [10, 31] {
            let mono: Vec<_> = (0..front::HOP * frames + 7)
                .map(|t| (t as f32 * 0.008).sin() * 0.72 + (t as f32 * 0.278).sin() * 0.15)
                .collect();
            let (wide, n) = front::pitch_spectrogram(&mono).unwrap();
            let (direct, length) = front::spectrogram(&mono).unwrap();
            assert_eq!(length, n);
            let edge = n * front::PITCH_MARGIN;
            assert_eq!(wide.len(), 2 * edge + direct.len());
            assert!(wide[edge..edge + direct.len()] == direct);
            assert!(wide[..edge].iter().any(|x| *x > 0.));
            assert!(wide[edge + direct.len()..].iter().any(|x| *x > 0.));
        }
    }
}
