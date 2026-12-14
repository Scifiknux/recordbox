use super::*;

fn signals(v: Vec<[i16; 5]>) -> Zoom {
    Zoom {
        bands: v.iter().map(|&[_, _, l, m, h]| [l, m, h]).collect(),
        tile_samples: TILE_MS * 48,
        colour: v.clone(),
        blue: v,
        whole: Vec::new(),
        rgb: Vec::new(),
        gain: [1.; 3],
        tiles: Cache::default(),
    }
}

#[test]
fn zoom_groups_keep_brief_peaks_and_cache_only_compatible_views() {
    let mut v = vec![[0; 5]; TILE_MS + 1];
    v[0][2] = 30000;
    let zoom = signals(v);
    let style = Style {
        full: 96.,
        half: false,
        down: false,
        mode: 2,
        gain: None,
    };
    let reduced = zoom.tile(0, 15, style);
    assert_eq!(reduced.len(), 15);
    assert!(reduced[0][0].top > 43.);
    assert_eq!(reduced[0][0].edge, [0, 78, 224, 255]);
    assert!(Arc::ptr_eq(&reduced, &zoom.tile(0, 15, style)));
    let expanded = zoom.tile(0, 16, style);
    assert_eq!(expanded.len(), 16);
    assert!(!Arc::ptr_eq(&reduced, &expanded));
    assert_eq!(zoom.tile(0, 21, style).len(), 20);
    let soft = zoom.tile(
        0,
        15,
        Style {
            gain: Some([50; 3]),
            ..style
        },
    );
    assert_eq!(soft[0][0].top, reduced[0][0].top * 0.5);
    assert_eq!(zoom.tile(1, 15, style).len(), 1);
    assert!(zoom.tile(2, 15, style).is_empty());
}

#[test]
#[ignore = "resized player columns from the private 7.2.19 comparison"]
fn tiles_against_original() {
    let bytes = std::fs::read(std::env::var("PREPDECK_TILE_ORACLE").unwrap()).unwrap();
    let mut rest = &bytes[..];
    let mut take = |n| {
        let (chunk, remaining) = rest.split_at(n);
        rest = remaining;
        chunk
    };
    let mut counts = [0; 4];
    let mut bad = [0; 4];
    let mut blank = 0;
    let mut max_y = 0f32;
    for case in 0..189 {
        let [target, tile, height, kind, mode, _] =
            std::array::from_fn(|_| u32::from_le_bytes(take(4).try_into().unwrap()) as usize);
        let zoom = signals(
            (0..2048)
                .map(|_| std::array::from_fn(|_| i16::from_le_bytes(take(2).try_into().unwrap())))
                .collect(),
        );
        let (inset, border) = match kind {
            0 => (27, 42),
            0x124 | 0x144 => (9, 18),
            0x224 | 0x244 => (15, 30),
            1 | 3 => (0, 8),
            _ => unreachable!(),
        };
        let full = (height - border) as f32;
        let base = match kind {
            1 => 0.,
            3 => height as f32 - 1.,
            _ => (height - 1 - inset) as f32 - (full - f32::from(mode != 3)) * 0.5,
        };
        let style = Style {
            full,
            half: matches!(kind, 1 | 3),
            down: kind == 3,
            mode: mode as u8,
            gain: Some([91, 138, 396]),
        };
        let got = zoom.tile(tile, target, style);
        assert_eq!(
            got.len(),
            u32::from_le_bytes(take(4).try_into().unwrap()) as usize
        );
        for (i, col) in got.iter().enumerate() {
            if mode == 3 {
                take(24); // transparent background
            }
            for (j, layer) in col.iter().take(if mode == 1 { 1 } else { 3 }).enumerate() {
                let mid = (layer.top + layer.bottom) * 0.5;
                for (v, (y, c)) in [
                    (layer.top, layer.edge),
                    (mid, layer.centre),
                    (layer.bottom, layer.edge),
                ]
                .into_iter()
                .enumerate()
                {
                    if mode == 3 && v == 1 {
                        continue;
                    }
                    let x = f32::from_le_bytes(take(4).try_into().unwrap());
                    let target_y = f32::from_le_bytes(take(4).try_into().unwrap());
                    let rgba = take(4);
                    assert!((x - (i as f32 + 0.5)).abs() < 0.0001);
                    if !target_y.is_finite() {
                        blank += 1;
                        continue;
                    }
                    let err = (base + y - target_y).abs();
                    max_y = max_y.max(err);
                    counts[mode] += 1;
                    if err > 0.0001 || rgba != c {
                        if bad[mode] < 6 {
                            eprintln!("case {case} mode {mode} x{i} layer{j}.{v}: {:.5} {c:?} expected {target_y} {rgba:?}", base+y);
                        }
                        bad[mode] += 1;
                    }
                }
            }
        }
    }
    assert!(rest.is_empty());
    eprintln!(
        "189 tiles, {counts:?} vertices, {blank} nonfinite, max span delta {max_y}, errors {bad:?}"
    );
    assert_eq!(bad, [0; 4]);
}
