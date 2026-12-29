package main

import "base:runtime"
import "core:sync"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
editor_source_edges :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	rl.SetPixelScale(1)
	defer compose_cache_forget()
	text := "é👩🏽‍💻日\n\nabc"
	for scale in ([]f32{1, 1.875}) {
		rl.SetPixelScale(scale)
		layout := compose_layout(text, 1, .Plain)
		testing.expect_value(t, len(layout.lines), 7)
		testing.expect_value(t, layout.lines[0], [2]int{0, len("é")})
		testing.expect_value(t, layout.lines[1], [2]int{len("é"), len("é👩🏽‍💻")})
		testing.expect_value(t, layout.lines[3][0], layout.lines[3][1])
		for line, i in layout.lines {
			testing.expect_value(t, editor_hit(layout, i, -1), line[0])
			testing.expect_value(t, editor_hit(layout, i, 1000), line[1])
		}
		testing.expect_value(t, editor_caret_row(layout, len("é")), 0)
		layout = compose_layout("ab", 1, .Plain, 1, "東京")
		testing.expect_value(t, editor_caret_row(layout, 1), 2)
		testing.expect_value(t, layout.lines[1], [2]int{1, 1})
		testing.expect_value(t, editor_hit(layout, 1, 1000), 1)
		testing.expect_value(t, len(compose_lines("ab", 1, .Plain)), 2)
	}
	rl.SetPixelScale(1)
}

@(test)
editor_paint_and_candidate_anchor :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(600, 200, "Editor geometry")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory := make([]u8, int(nendo.min_memory_size()))
	defer delete(memory)
	previous := nendo.current_context()
	defer nendo.set_context(previous)
	nendo.init(memory, {600, 200}, {})
	nendo.set_measure_text(measure_text, nil)
	defer rl.SetPixelScale(1)
	text := "aéb"
	head := len("aé")
	for scale in ([]f32{1, 1.875}) {
		rl.SetPixelScale(scale)
		for face in ([]string{"Liberation Sans", "Manrope"}) {
			THEME_FONT = face
			apply_theme_fonts()
			size := face == "Manrope" ? u16(21) : u16(13)
			for masked in ([]bool{false, true}) {
				layout := field_layout(text, size, head, "日本", masked)
				nendo.begin()
				if nendo.box(nendo.id("Editor"))({align = {y = .Center}}) {
					editor_paint(&layout, 0, text, "日本", 1, head, head, nendo.id("Selection"), 16)
				}
				commands := nendo.end(0)
				row := nendo.element(nendo.id("Editor")).rect
				sel := nendo.element(nendo.id("Selection")).rect
				x := editor_x(layout.cells[:], head)
				testing.expect(t, abs(caret_bounds().x - row.x - x) < 0.01)
				testing.expect_value(t, sel.x, row.x + layout.cells[0].right)
				testing.expect_value(t, sel.width, layout.cells[1].right - layout.cells[0].right)
				testing.expect_value(t, editor_hit(&layout, 0, x), head)
				testing.expect_value(t, editor_hit(&layout, 0, x - 1), head)
				painted := false
				for command in commands {
					if command.kind != .Text {continue}
					if masked {testing.expect(t, command.text.text == "*" || command.text.text == "**")}
					if command.text.text == (masked ? "**" : "日本") &&
					   abs(command.rect.x - sel.x - sel.width) < 0.01 {painted = true}
				}
				testing.expect(t, painted, "preedit starts at the selection edge")
			}
		}
	}
}

@(test)
editor_selection_inside_grapheme :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	memory := make([]u8, int(nendo.min_memory_size()))
	defer delete(memory)
	previous := nendo.current_context()
	defer nendo.set_context(previous)
	nendo.init(memory, {600, 200}, {})
	nendo.set_measure_text(measure_text, nil)
	rl.SetPixelScale(1)

	// Word commands can stop between the e and its combining accent.
	text := "cafe\u0301 latte"
	layout := field_layout(text, 14, 4, "")
	for end in ([]int{0, len(text)}) {
		nendo.begin()
		if nendo.box(nendo.id("Editor"))({}) {
			editor_paint(&layout, 0, text, "", min(4, end), max(4, end), 4, nendo.id("Selection"), 16)
		}
		runs := 0
		for command in nendo.end(0) {
			if command.kind != .Text {continue}
			first := runs == 0
			testing.expect_value(t, command.text.text, first ? text[:6] : text[6:])
			testing.expect_value(t, command.text.color, first == (end == 0) ? ON_ACCENT : TEXT)
			runs += 1
		}
		testing.expect_value(t, runs, 2)
	}
}
