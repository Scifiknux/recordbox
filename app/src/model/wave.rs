//! The waveform cache stores levels for editing and the measured player
//! columns. Old entries can still be read and exported without reanalysis.

use super::Waveform;
use std::sync::Arc;

pub type BandWave = Arc<(Vec<[u8; 3]>, Vec<[u8; 3]>)>;

/// All columns come from one analysis pass. Sizes are in columns, except
/// for the three per-track gain percentages. Colour detail uses the same
/// packed big-endian words as the player, including two reserved low bits.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct MeasuredWave {
    pub blue: [u8; 400],
    pub small: [u8; 100],
    pub blue_detail: Vec<u8>,
    pub rgb: Vec<[u8; 6]>,
    pub rgb_detail: Vec<[u8; 2]>,
    pub bands: BandWave,
    pub gain: [u16; 3],
}

const HEADER: &[u8; 5] = b"\x03WAVE";
const FIXED: usize = HEADER.len() + 12 + 400 + 100 + 1200 * (6 + 3) + 6;

impl MeasuredWave {
    pub(super) fn encode(&self, linear: &[[u8; 8]]) -> Vec<u8> {
        let blue = self.blue_detail.len();
        let detail = self.rgb_detail.len();
        debug_assert_eq!(self.bands.0.len(), detail);
        debug_assert_eq!(self.bands.1.len(), 1200);
        debug_assert_eq!(self.rgb.len(), 1200);
        let mut out = Vec::with_capacity(FIXED + linear.len() * 8 + blue + detail * 5);
        out.extend_from_slice(HEADER);
        for count in [linear.len(), blue, detail] {
            out.extend_from_slice(&(count as u32).to_le_bytes());
        }
        out.extend_from_slice(linear.as_flattened());
        out.extend_from_slice(&self.blue);
        out.extend_from_slice(&self.small);
        out.extend_from_slice(&self.blue_detail);
        out.extend_from_slice(self.rgb.as_flattened());
        out.extend_from_slice(self.rgb_detail.as_flattened());
        out.extend_from_slice(self.bands.0.as_flattened());
        out.extend_from_slice(self.bands.1.as_flattened());
        out.extend_from_slice(self.gain.map(u16::to_be_bytes).as_flattened());
        out
    }

    pub(super) fn recognised(bytes: &[u8]) -> bool {
        bytes.starts_with(HEADER)
    }

    pub(super) fn decode(bytes: &[u8]) -> Option<Waveform> {
        let mut data = bytes.strip_prefix(HEADER)?;
        let mut count = || Some(u32::from_le_bytes(take(&mut data, 4)?.try_into().ok()?) as usize);
        let linear = count()?;
        let blue_len = count()?;
        let detail = count()?;
        // Validate the complete footprint before allocating from stored counts.
        let expected = FIXED
            .checked_add(linear.checked_mul(8)?)?
            .checked_add(blue_len)?
            .checked_add(detail.checked_mul(5)?)?;
        if expected != bytes.len() || detail == 0 || blue_len == 0 || linear == 0 {
            return None;
        }
        let frames = read(&mut data, linear)?;
        let blue = take(&mut data, 400)?.try_into().ok()?;
        let small = take(&mut data, 100)?.try_into().ok()?;
        let blue_detail = take(&mut data, blue_len)?.to_vec();
        let rgb = read(&mut data, 1200)?;
        let rgb_detail = read(&mut data, detail)?;
        let bands = Arc::new((read(&mut data, detail)?, read(&mut data, 1200)?));
        let gains: [[u8; 2]; 3] = read(&mut data, 3)?.try_into().ok()?;
        let gain = gains.map(u16::from_be_bytes);
        let measured = MeasuredWave {
            blue,
            small,
            blue_detail,
            rgb,
            rgb_detail,
            bands,
            gain,
        };
        Some(Waveform {
            frames,
            measured: Some(Arc::new(measured)),
        })
    }
}

fn take<'a>(data: &mut &'a [u8], n: usize) -> Option<&'a [u8]> {
    let (result, rest) = data.split_at_checked(n)?;
    *data = rest;
    Some(result)
}

fn read<const N: usize>(data: &mut &[u8], count: usize) -> Option<Vec<[u8; N]>> {
    let bytes = take(data, count.checked_mul(N)?)?;
    Some(bytes.as_chunks::<N>().0.to_vec())
}
