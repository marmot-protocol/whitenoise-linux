//! SVG attachments are untrusted documents. They are parsed and drawn here,
//! inside the one-shot wn-image helper (app/image.c), never in the app.
//!
//! A document reaches nothing outside its own bytes. usvg runs no scripts
//! and makes no network requests. `<image>` accepts only data: URLs; usvg
//! would otherwise read file paths from disk. SVGZ is not compiled in, and
//! text draws with the Liberation faces embedded below, never host fonts.

use std::ffi::c_int;
use std::ptr::null_mut;
use std::slice;
use std::sync::Arc;

use resvg::tiny_skia::{PixmapMut, Transform};
use resvg::usvg::{fontdb, ImageHrefResolver, Options, Tree};

// Staged by scripts/build.sh before wn-image builds.
// ponytail: Liberation covers Latin, Greek and Cyrillic only; CJK, emoji and
// other scripts in SVG text do not draw. Embed a Noto subset (or the bundled
// symbol faces) here when drawings with such text turn up.
const FONTS: [&[u8]; 5] = [
    include_bytes!("../vendor/fonts/LiberationSans-Regular.ttf"),
    include_bytes!("../vendor/fonts/LiberationSans-Bold.ttf"),
    include_bytes!("../vendor/fonts/LiberationSans-Italic.ttf"),
    include_bytes!("../vendor/fonts/LiberationSans-BoldItalic.ttf"),
    include_bytes!("../vendor/fonts/LiberationMono-Regular.ttf"),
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

