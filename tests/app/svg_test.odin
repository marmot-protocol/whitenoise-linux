package main

import "core:testing"

@(test)
svg_attachment_route :: proc(t: ^testing.T) {
	// Senders label SVG files inconsistently; the name alone reaches the image path.
	for mime in ([]string{"image/svg+xml", "application/octet-stream", "text/xml", "application/pdf", ""}) {
		testing.expect_value(t, media_kind("Drawing.SVG", mime), Media_Kind.Image)
	}
}

@(test)
svg_attachment_copies_as_png :: proc(t: ^testing.T) {
	svg :: `<svg xmlns="http://www.w3.org/2000/svg" width="4096" height="1"><rect width="4096" height="1" fill="#f00"/></svg>`
	png := clipboard_image_png(transmute([]u8)string(svg), context.allocator)
	defer delete(png)
	if !testing.expect(t, len(png) >= 24) {return}
	testing.expect_value(t, string(png[:8]), "\x89PNG\r\n\x1a\n")
	testing.expect_value(t, string(png[12:24]), "IHDR\x00\x00\x10\x00\x00\x00\x00\x01")
}
