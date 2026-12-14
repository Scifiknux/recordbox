//! On macOS the whole-track strip is scaled into a transparent bitmap
//! at the display's pixel density. Blending that bitmap darkens its
//! partially covered edges a second time. A single linear texture lookup
//! makes the quiet transients noticeably brighter and thicker.

use core_graphics::base::{
    kCGBitmapByteOrder32Little, kCGImageAlphaPremultipliedFirst, kCGImageAlphaPremultipliedLast,
};
use core_graphics::color_space::{kCGColorSpaceSRGB, CGColorSpace};
use core_graphics::context::CGContext;
use core_graphics::geometry::{CGPoint, CGRect, CGSize};
use core_graphics::gradient::{CGGradient, CGGradientDrawingOptions};
use eframe::egui::ColorImage;

fn srgb() -> Option<CGColorSpace> {
    // SAFETY: the system colour-space name lives for the entire process.
    CGColorSpace::create_with_name(unsafe { kCGColorSpaceSRGB })
}

fn bitmap(space: &CGColorSpace, w: usize, h: usize) -> CGContext {
    CGContext::create_bitmap_context(None, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedLast)
}

// WidgetLoudView::createWholeImage draws each Blue or RGB column as two
// overlapping lines. The white underlay follows the high frequencies.
// The gradient continues past the last filled pixel, even at full height.
pub(super) fn colour_strip(src: &[[u8; 6]], mode: u8, peak: f32) -> Option<ColorImage> {
    let width = src.len();
    if width == 0 || width > 4096 {
        return None;
    }
    let space = srgb()?;
    let mut cg = bitmap(&space, width, 25);
    let unit = |v: u8| (v as f32 * (1. / 255.)) as f64;
    let top = |v: i8| {
        let y = ((v as f32 + peak) * 0.5 * peak.recip()).clamp(0., 1.);
        (1. - y).mul_add(50., -1.)
    };
    cg.set_rgb_fill_color(1., 1., 1., unit(128));
    for (x, col) in src.iter().enumerate() {
        let rect = |y: f32| {
            CGRect::new(
                &CGPoint::new(x as f64, 1.),
                &CGSize::new(1., (24. - y.max(0.)) as f64),
            )
        };
        let white = top(col[5] as i8);
        if white < 24. {
            cg.fill_rect(rect(white));
        }
        let y = top(super::colour_level(col));
        if y >= 24. {
            continue;
        }
        let [r, g, b, _] = super::colour(*col, mode).to_array().map(unit);
        let gradient = CGGradient::create_with_color_components(
            &space,
            &[r, g, b, unit(128), r, g, b, 1.],
            &[0., 1.],
            2,
        );
        cg.save();
        cg.clip_to_rect(rect(y));
        cg.translate(0., 25.);
        cg.scale(1., -1.);
        cg.draw_linear_gradient(
            &gradient,
            CGPoint::new(0., y as f64),
            CGPoint::new(0., 25.),
            CGGradientDrawingOptions::all(),
        );
        cg.restore();
    }
    Some(ColorImage::from_rgba_premultiplied([width, 25], cg.data()))
}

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
    let space = srgb()?;
    // Core Graphics uses different interpolation paths for RGBA and
    // native BGRA bitmaps. For an opaque blue row against transparency
    // the former yields 169 with coverage 192 instead of 168 with 191.
    let native = |w: usize, h: usize| {
        CGContext::create_bitmap_context(
            None,
            w,
            h,
            8,
            w * 4,
            &space,
            kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little,
        )
    };
    let mut source = native(sw, sh);
    for (dest, pixel) in source.data().chunks_exact_mut(4).zip(&image.pixels) {
        let [r, g, b, a] = pixel.to_array();
        dest.copy_from_slice(&[b, g, r, a]);
    }
    let src = source.create_image()?;
    let mut result = native(w, h);
    let area = CGRect::new(&CGPoint::new(0., 0.), &CGSize::new(w as f64, h as f64));
    result.draw_image(area, &src);
    // The intermediate already contains premultiplied colour. The second
    // multiplication happens in sRGB, not linear light. In particular the
    // bottom edge of the blue band goes from 225 to 168 to 126.
    let pixels = result.data();
    for pixel in pixels.chunks_exact_mut(4) {
        pixel.swap(0, 2);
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
        assert_eq!(image.pixels[55 * 24 + 5].to_array(), [0, 47, 126, 191]);
        assert!(at(56) < 5);
        assert!(scaled(&source, [0, 58]).is_none());
        assert!(scaled(&source, [usize::MAX, 58]).is_none());
    }
}
