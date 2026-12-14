use super::*;

#[test]
fn asymmetric_colour_and_silent_columns_are_finite() {
    let peaks = [[16384, -8192, 0, 0, 0], [30000, -5000, 0, 12000, 0]];
    let mut blue = Blue::new(16, 11290);
    let mut c = layers(&peaks, 0, 101., false, false, None);
    assert_eq!((c[0].top, c[0].bottom), (26., -13.5));
    assert_eq!(c[0].centre, [255; 4]);
    for i in 0..2 {
        c = layers(&peaks, i, 101., false, false, Some(&mut blue));
        assert!(c.iter().all(|p| p.top.is_finite() && p.bottom.is_finite()));
        assert_eq!(c[0].edge[3], 255);
        if i == 0 {
            assert!(c[1..].iter().all(|p| p.top < p.bottom));
            assert_eq!(c[1].edge, c[0].centre);
            assert_eq!(c[2].edge, c[1].centre);
        }
    }
}

#[test]
#[ignore = "vertices from the private enlarged colour comparison"]
fn colour_against_original() {
    let bytes = std::fs::read(std::env::var("PREPDECK_COLOUR_ORACLE").unwrap()).unwrap();
    let mut rest = &bytes[..];
    let mut ncols = [0; 2];
    let mut errs = [0; 2];
    let mut peak_errs = 0;
    let mut n = 0;
    let mut max = 0f32;
    let mut count = 0;
    let mut empty = 0;
    while !rest.is_empty() {
        let mut take = |len| {
            let (a, b) = rest.split_at(len);
            rest = b;
            a
        };
        let [w, ms, height, kind, mode, pattern] =
            std::array::from_fn(|_| u32::from_le_bytes(take(4).try_into().unwrap()) as usize);
        let mut read = || std::array::from_fn(|_| i16::from_le_bytes(take(2).try_into().unwrap()));
        let data: Vec<Peaks> = (0..ms).map(|_| read()).collect();
        let peaks: Vec<_> = (0..w)
            .map(|i| {
                let (a, b) = super::super::span(i, ms, w);
                column(&data, a, b)
            })
            .collect();
        let (inset, border) = match kind {
            0 => (27, 42),
            0x124 | 0x144 => (9, 18),
            0x224 | 0x244 => (15, 30),
            1 => (8, 8),
            3 => (0, 8),
            _ => unreachable!(),
        };
        let full = (height - border) as f32;
        let base = match kind {
            1 => 0.,
            3 => height as f32 - 1.,
            _ => (height - 1 - inset) as f32 - (full - 1.) * 0.5,
        };
        let mut blue = (mode == 0).then(|| Blue::new(w, ms * 48));
        for i in 0..w {
            let expected: Peaks =
                std::array::from_fn(|_| i16::from_le_bytes(take(2).try_into().unwrap()));
            if expected != peaks[i] {
                if peak_errs < 3 {
                    eprintln!("case {n} col {i} expected {expected:?} got {:?}", peaks[i]);
                }
                peak_errs += 1;
            }
            let result = layers(
                &peaks,
                i,
                full,
                kind == 1 || kind == 3,
                kind == 3,
                blue.as_mut(),
            );
            ncols[mode] += 1;
            for (j, layer) in result
                .iter()
                .take(if mode == 0 { 3 } else { 1 })
                .enumerate()
            {
                let mut bad = false;
                for (y, col) in [
                    (layer.top, layer.edge),
                    ((layer.top + layer.bottom) * 0.5, layer.centre),
                    (layer.bottom, layer.edge),
                ] {
                    let h = f32::from_le_bytes(take(4).try_into().unwrap());
                    let colour = take(4);
                    if !h.is_finite() {
                        // Silent inner Blue layers have no drawable span.
                        // Their colour still contributes to a grouped tile.
                        assert!(mode == 0 && j > 0);
                        assert!(layer.top.is_finite() && layer.bottom.is_finite());
                        assert!(layer.top < layer.bottom);
                        assert_eq!(col, colour, "case {n} col {i} layer {j}");
                        empty += 1;
                        continue;
                    }
                    count += 1;
                    max = max.max((base + y - h).abs());
                    if (base + y - h).abs() > 0.0001 || col != colour {
                        if !bad && errs[mode] < 8 {
                            eprintln!("case {n} {mode} {pattern} col {i} {j} {expected:?} expected {h} {colour:?}, got {} {col:?}",base+y);
                        }
                        bad = true;
                    }
                }
                if bad {
                    errs[mode] += 1;
                }
            }
        }
        n += 1;
    }
    eprintln!("{n} views {ncols:?} columns, {count} visible vertices, {empty} empty, {peak_errs} peak errors, max span delta {max}, layer errors {errs:?}");
    assert_eq!(n, 378);
    assert_eq!(empty, 30558);
    assert_eq!(count, 1662378);
    assert_eq!(peak_errs, 0);
    assert_eq!(errs, [0, 0]);
}
