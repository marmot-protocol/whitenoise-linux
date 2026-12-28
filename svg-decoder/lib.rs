//! SVG attachments are untrusted documents. They are parsed and drawn here,
//! inside the one-shot wn-image helper (app/image.c), never in the app.
//!
//! A document reaches nothing outside its own bytes. usvg runs no scripts
//! and makes no network requests. `<image>` accepts only data: URLs; usvg
//! would otherwise read file paths from disk. SVGZ is not compiled in, and
//! text draws with the faces embedded below, never host fonts.

use std::ffi::c_int;
use std::ptr::null_mut;
use std::slice;
use std::sync::Arc;

use resvg::tiny_skia::{PixmapMut, Transform};
use resvg::usvg::{fontdb, ImageHrefResolver, Options, Tree};

// Staged by scripts/build.sh before wn-image builds.
// No bundled face covers CJK, Arabic, Thai, Bengali or emoji.
const FONTS: [&[u8]; 9] = [
    include_bytes!("../vendor/fonts/LiberationSans-Regular.ttf"),
    include_bytes!("../vendor/fonts/LiberationSans-Bold.ttf"),
    include_bytes!("../vendor/fonts/LiberationSans-Italic.ttf"),
    include_bytes!("../vendor/fonts/LiberationSans-BoldItalic.ttf"),
    include_bytes!("../vendor/fonts/LiberationMono-Regular.ttf"),
    include_bytes!("../vendor/fonts/NotoSansMath-Regular.ttf"),
    include_bytes!("../vendor/fonts/NotoSansSymbols-Regular.ttf"),
    include_bytes!("../vendor/fonts/NotoSansSymbols2-Regular.ttf"),
    include_bytes!("../vendor/fonts/Kalam-Regular.ttf"),
];

pub struct WnSvg(Tree);

fn options() -> Options<'static> {
    let mut fonts = fontdb::Database::new();
    for face in FONTS {
        fonts.load_font_source(fontdb::Source::Binary(Arc::new(face)));
    }
    // usvg falls back to the serif family when no named family matches.
    fonts.set_serif_family("Liberation Sans");
    fonts.set_sans_serif_family("Liberation Sans");
    fonts.set_cursive_family("Liberation Sans");
    fonts.set_fantasy_family("Liberation Sans");
    fonts.set_monospace_family("Liberation Mono");
    Options {
        font_family: "Liberation Sans".to_owned(),
        image_href_resolver: ImageHrefResolver {
            resolve_data: ImageHrefResolver::default_data_resolver(),
            resolve_string: Box::new(|_, _| None),
        },
        fontdb: Arc::new(fonts),
        ..Options::default()
    }
}

/// Parses `size` bytes of SVG text. Returns NULL unless they form an SVG
/// document; otherwise stores its intrinsic size, finite and positive.
///
/// # Safety
/// `data` points to `size` readable bytes; `width` and `height` are writable.
#[no_mangle]
pub unsafe extern "C" fn wn_svg_parse(
    data: *const u8,
    size: usize,
    width: *mut f32,
    height: *mut f32,
) -> *mut WnSvg {
    if data.is_null() || width.is_null() || height.is_null() {
        return null_mut();
    }
    let Ok(text) = std::str::from_utf8(slice::from_raw_parts(data, size)) else {
        return null_mut();
    };
    let Ok(tree) = Tree::from_str(text, &options()) else {
        return null_mut();
    };
    *width = tree.size().width();
    *height = tree.size().height();
    Box::into_raw(Box::new(WnSvg(tree)))
}

/// Draws the whole document scaled to `width` x `height` into `rgba`, which
/// holds `width * height * 4` bytes, as straight (not premultiplied) RGBA.
/// Returns 0 when the size is unusable.
///
/// # Safety
/// `svg` came from `wn_svg_parse`; `rgba` is writable for the whole image.
#[no_mangle]
pub unsafe extern "C" fn wn_svg_render(
    svg: *const WnSvg,
    width: u32,
    height: u32,
    rgba: *mut u8,
) -> c_int {
    let Some(len) = (width as usize)
        .checked_mul(height as usize)
        .and_then(|n| n.checked_mul(4))
    else {
        return 0;
    };
    if svg.is_null() || rgba.is_null() {
        return 0;
    }
    let tree = &(*svg).0;
    let pixels = slice::from_raw_parts_mut(rgba, len);
    pixels.fill(0);
    {
        let Some(mut pixmap) = PixmapMut::from_bytes(pixels, width, height) else {
            return 0;
        };
        let size = tree.size();
        let scale =
            Transform::from_scale(width as f32 / size.width(), height as f32 / size.height());
        resvg::render(tree, scale, &mut pixmap);
    }
    // tiny-skia draws premultiplied color; the app uploads straight alpha.
    for pixel in pixels.chunks_exact_mut(4) {
        let alpha = pixel[3] as u32;
        if alpha != 0 && alpha != 255 {
            for channel in &mut pixel[..3] {
                *channel = ((*channel as u32 * 255 + alpha / 2) / alpha).min(255) as u8;
            }
        }
    }
    1
}

/// # Safety
/// `svg` came from `wn_svg_parse` and is not used afterwards.
#[no_mangle]
pub unsafe extern "C" fn wn_svg_free(svg: *mut WnSvg) {
    if !svg.is_null() {
        drop(Box::from_raw(svg));
    }
}
