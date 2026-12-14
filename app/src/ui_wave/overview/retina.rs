//! On macOS the whole-track strip is scaled into a transparent bitmap
//! at the display's pixel density. Blending that bitmap darkens its
//! partially covered edges a second time. A single linear texture lookup
//! makes the quiet transients noticeably brighter and thicker.

use core_graphics::base::kCGImageAlphaPremultipliedLast;
use core_graphics::color_space::{kCGColorSpaceSRGB, CGColorSpace};
use core_graphics::context::CGContext;
use core_graphics::geometry::{CGPoint, CGRect, CGSize};
use eframe::egui::ColorImage;

pub(super) fn scaled(image: &ColorImage, [w, h]: [usize; 2]) -> Option<ColorImage> {
    let [sw, sh] = image.size;
    if w == 0
        || h == 0
        || sw == 0
        || sh == 0
        || sw.checked_mul(sh)? > 512 * 1024
        || w.checked_mul(h)? > 512 * 1024
    {
        return None;
    }
    // SAFETY: the immutable colour-space name belongs to CoreGraphics for
    // the lifetime of the process. Both bitmaps allocate their own storage.
    let space = CGColorSpace::create_with_name(unsafe { kCGColorSpaceSRGB })?;
    let bitmap = |width, height| {
        CGContext::create_bitmap_context(
            None,
            width,
            height,
            8,
            width * 4,
            &space,
            kCGImageAlphaPremultipliedLast,
        )
    };
    let mut source = bitmap(sw, sh);
    for (dest, pixel) in source.data().chunks_exact_mut(4).zip(&image.pixels) {
        dest.copy_from_slice(&pixel.to_array());
    }
    let src = source.create_image()?;
    let mut result = bitmap(w, h);
    let area = CGRect::new(&CGPoint::new(0., 0.), &CGSize::new(w as f64, h as f64));
    result.draw_image(area, &src);
    // The intermediate already contains premultiplied colour. The second
    // multiplication happens in sRGB, not linear light. In particular the
    // bottom edge of the blue band goes from 225 to 168 to 126.
    let pixels = result.data();
    for pixel in pixels.chunks_exact_mut(4) {
        let coverage = u16::from(pixel[3]);
        if coverage != 255 {
            for c in &mut pixel[..3] {
                *c = ((u16::from(*c) * coverage + 127) / 255) as u8;
            }
        }
    }
    Some(ColorImage::from_rgba_premultiplied([w, h], pixels))
}

#[cfg(test)]
mod tests {
    use super::*;
    use eframe::egui::Color32;

    #[test]
    fn edge_coverage_and_orientation_survive_display_scaling() {
        let blue = Color32::from_rgb(0, 85, 225);
        let mut source = ColorImage::new([12, 25], blue);
        source.pixels[..12].fill(Color32::WHITE);
        source.pixels[12 * 24..].fill(Color32::TRANSPARENT);
        let image = scaled(&source, [24, 58]).unwrap();
        assert_eq!(image.pixels[5], Color32::WHITE);
        assert_eq!(image.pixels[52 * 24 + 5], blue);
        let at = |row: usize| image.pixels[row * 24 + 5].b();
        assert!((119..=131).contains(&at(55)));
        assert!(at(56) < 5);
        assert!(scaled(&source, [0, 58]).is_none());
        assert!(scaled(&source, [usize::MAX, 58]).is_none());
    }
}
