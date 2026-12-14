package main

import "core:testing"

@(test)
svg_attachment_route :: proc(t: ^testing.T) {
	// Senders label SVG files inconsistently; the name alone reaches the image path.
	for mime in ([]string{"image/svg+xml", "application/octet-stream", "text/xml", "application/pdf", ""}) {
		testing.expect_value(t, media_kind("Drawing.SVG", mime), Media_Kind.Image)
	}
}
