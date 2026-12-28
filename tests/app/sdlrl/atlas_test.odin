package sdlrl

import "core:c"
import "core:sync"
import "core:testing"
import sdl "vendor:sdl3"

@(private = "file")
TEST_FONT :: "vendor/fonts/Kalam-Regular.ttf"
@(private = "file")
TEST_BOLD :: "vendor/fonts/Kalam-Bold.ttf"

@(private = "file")
ink_at :: proc(t: ^testing.T, box: sdl.Rect) -> int {
	surface := sdl.RenderReadPixels(state.renderer, nil)
	testing.expect(t, surface != nil, "read the rendered frame")
	if surface == nil {return 0}
	defer sdl.DestroySurface(surface)
	ink := 0
	for y in box.y ..< box.y + box.h {
		for x in box.x ..< box.x + box.w {
			r, g, b, a: u8
			sdl.ReadSurfacePixel(surface, x, y, &r, &g, &b, &a)
			ink += int(r)
		}
	}
	return ink
}

@(test)
test_glyph_atlas_reuse :: proc(t: ^testing.T) {
	sync.lock(&sdl_test_mutex)
	defer sync.unlock(&sdl_test_mutex)
	white := Color{255, 255, 255, 255}
	first_ink: int
	for pass in 0 ..< 2 {
		InitWindow(256, 128, "Atlas reuse", driver = .Software)
		LoadFontStack(1, {TEST_FONT})
		LoadFontStack(2, {TEST_BOLD})
		BeginDrawing()
		DrawTextLine(1, 16, "Marmot", 4, 4, 0, white)
		DrawTextLine(2, 16, "Marmot", 4, 24, 0, white)
		DrawTextLine(1, 24, "Marmot", 4, 44, 0, white)
		testing.expect_value(t, len(state.atlases), 1)
		pen := [2]i32{state.atlases[0].pen_x, state.atlases[0].pen_y}
		DrawTextLine(1, 16, "tomraM", 4, 84, 0, white)
		testing.expect_value(t, [2]i32{state.atlases[0].pen_x, state.atlases[0].pen_y}, pen)
		ink := ink_at(t, {0, 0, 256, 128})
		testing.expect(t, ink > 0, "glyphs draw after the renderer is recreated")
		if pass == 0 {first_ink = ink}
		testing.expect_value(t, ink, first_ink)
		EndDrawing()
		CloseWindow()
	}
}

@(test)
test_glyph_atlas_eviction :: proc(t: ^testing.T) {
	sync.lock(&sdl_test_mutex)
	defer sync.unlock(&sdl_test_mutex)
	InitWindow(256, 128, "Atlas eviction", driver = .Software)
	defer CloseWindow()
	LoadFontStack(1, {TEST_FONT})
	white := Color{255, 255, 255, 255}
	area := sdl.Rect{0, 0, 64, c.int(64)}

	BeginDrawing()
	DrawTextLine(1, 32, "g", 8, 8, 0, white)
	hot_ink := ink_at(t, area)
	testing.expect(t, hot_ink > 0)
	DrawTextLine(1, 600, "M", 0, 0, 0, white)
	EndDrawing()
	hot := get_glyph(1, 32, 'g', false, get_ascii_table(1, 32, false))
	for i in 1 ..< ATLAS_LIMIT * 12 {
		BeginDrawing()
		DrawTextLine(1, 32, "g", 8, 8, 0, white)
		testing.expect_value(t, ink_at(t, area), hot_ink)
		DrawTextLine(1, u16(600 + i), "M", 0, 0, 0, white)
		EndDrawing()
	}
	testing.expect_value(t, len(state.atlases), ATLAS_LIMIT)
	kept := get_glyph(1, 32, 'g', false, get_ascii_table(1, 32, false))
	testing.expect(t, kept.rasterized && kept.atlas == hot.atlas && kept.src == hot.src)
	oldest := get_glyph(1, 610, 'M', false, get_ascii_table(1, 610, false))
	testing.expect(t, !oldest.rasterized, "an atlas unused for many frames is recycled")

	BeginDrawing()
	DrawTextLine(1, 610, "M", 0, -200, 0, white)
	testing.expect(t, ink_at(t, {0, 0, 256, 128}) > 0, "an evicted glyph rasterizes again")
	EndDrawing()

	BeginDrawing()
	for i in 0 ..< ATLAS_LIMIT * 8 {
		DrawTextLine(1, u16(1000 + i), "M", 0, 0, 0, white)
	}
	testing.expect(t, len(state.atlases) > ATLAS_LIMIT, "one busy frame may exceed the limit")
	first := get_glyph(1, 1000, 'M', false, get_ascii_table(1, 1000, false))
	testing.expect(t, first.rasterized, "a glyph drawn this frame is never evicted")
	EndDrawing()
}
