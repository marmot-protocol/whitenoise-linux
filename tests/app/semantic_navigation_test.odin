package main

import "base:runtime"
import "core:fmt"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(private = "file")
NAV_TEST_SOURCE :: `base = "dark"
[style]
nav-leading = true
nav-inset = true
nav-title = 17
nav-detail = 13
nav-arrow = 24
nav-gap = 14
nav-radius = 0
`

@(test)
navigation_compilation :: proc(t: ^testing.T) {
	base := default_pack()
	base.accent_base[2] = {4, 150, 90, 255}
	base.plate_inset = {40, 50, 60, 255}
	base.hover = {30, 70, 80, 255}
	pack := parse_theme("Candidate", "candidate", NAV_TEST_SOURCE, base)
	pack.border_w = 3
	style := compile_navigation(&pack, 2, false)
	pack.nav_leading = false
	pack.accent_base[2] = {}
	testing.expect(t, style.leading)
	testing.expect_value(t, style.row.color, base.plate_inset)
	testing.expect_value(t, style.row.radius, nendo.Radius{})
	testing.expect_value(t, style.row.gap, u16(14))
	testing.expect_value(t, style.title.size, u16(17))
	testing.expect_value(t, style.detail.size, u16(13))
	testing.expect_value(t, style.arrow.size, u16(24))
	scene := prepare_navigation({"Help", "Help", ""}, style, true, true, 44, 0)
	testing.expect_value(t, scene.style.row.height.min, f32(44))
	testing.expect_value(t, scene.style.row.border, kb_ring(base.accent_base[2], 3))
	testing.expect_value(t, scene.style.row.color, style.hover)
	testing.expect_value(t, style.row.height.min, f32(30))
	testing.expect_value(t, style.row.border, nendo.Border{})

	pack.nav_title, pack.nav_detail, pack.nav_arrow = -1, 1e30, 0
	pack.nav_gap, pack.nav_radius = 100, -1
	fallback := compile_navigation(&pack, 0, true)
	testing.expect_value(t, fallback.title.size, u16(13))
	testing.expect_value(t, fallback.detail.size, u16(11))
	testing.expect_value(t, fallback.arrow.size, u16(18))
	testing.expect_value(t, fallback.row.gap, u16(10))
	testing.expect_value(t, fallback.row.radius, nendo.radius(5))
	testing.expect_value(t, fallback.detail.color, fallback.title.color)
}

@(test)
settings_navigation_presentation :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(480, 800, "Settings navigation")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	memory: []u8
	init_layout(&memory, 32768, {480, 800})
	defer delete(memory)
	defer wrap_clear()
	for _, index in THEME_SOURCES {
		for slot in 0 ..< 5 {
			apply_theme(index, slot)
			style := active_navigation
			testing.expect(t, !style.leading)
			testing.expect_value(t, style.title.color, TEXT)
			testing.expect_value(t, style.detail.color, TEXT_DIM)
			testing.expect_value(t, style.arrow.color, TEXT_DIM)
			testing.expect_value(t, style.row.radius, rr(5))
			testing.expect_value(t, style.hover, HOVER)
			testing.expect_value(t, style.focus, kb_ring(ACCENT))
		}
	}

	ui := Ui_State{page = .Settings, selected = -1, prefs = default_prefs()}
	ui.account_ref = "synthetic"
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; kb_focus = ""}
	original := theme_packs[0]
	candidate := parse_theme("Candidate", "candidate", NAV_TEST_SOURCE, original)
	preview := compile_navigation(&candidate, 0, false)
	testing.expect(t, preview.leading && !active_navigation.leading)
	defer {theme_packs[0] = original}
	for locale in ([]string{"en", "de"}) {
		set_locale(locale)
		UI_ZOOM = locale == "en" ? 1 : 2
		refresh_ui_scale()
		nendo.set_dimensions({480 / UI_ZOOM, 800 / UI_ZOOM})
		for variation in 0 ..< 3 {
			custom := variation == 1
			theme_packs[0] = custom ? candidate : original
			apply_theme(0, 0)
			nendo.set_pointer({-1, -1}, .Up)
			settings_open(&ui, nil, .Help, anchor = "SupportChat")
			for _ in 0 ..< 3 {settings_test_frame(&ui)}
			kb_focus = "SupportChat"
			commands := settings_test_frame(&ui)
			registered := 0
			for id in settings_check_ids[:settings_check_count] {
				if id == "SupportChat" {registered += 1}
			}
			testing.expect_value(t, registered, 1)
			testing.expect_value(t, kb_focus, "SupportChat")
			id := nendo.id("SupportChat")
			row := nendo.element(id).rect
			testing.expect(t, row.height >= settings_tap_size(30))
			testing.expect(t, row.x >= 0 && row.x + row.width <= 480 / UI_ZOOM + 0.1)
			title, detail, arrow, ring: bool
			for cmd in commands {
				r := cmd.rect
				if r.y < row.y || r.y >= row.y + row.height {continue}
				if cmd.kind == .Border && cmd.border.color == ACCENT {ring = true}
				if cmd.kind != .Text || r.x < row.x {continue}
				testing.expect(t, r.x + r.width <= row.x + row.width - 4 + 0.1)
				testing.expect(t, r.y + r.height <= row.y + row.height)
				if cmd.text.text == "›" {
					arrow = true
					testing.expect_value(t, cmd.text.size, u16(custom ? 24 : 18))
					testing.expect(t, (r.x < row.x + row.width / 2) == custom)
					nendo.set_pointer({r.x + r.width / 2, r.y + r.height / 2}, .Up)
					testing.expect(t, nendo.pointer_over(id))
				} else if cmd.text.size == (custom ? 17 : 13) {
					title = true
				} else if cmd.text.size == (custom ? 13 : 11) {
					detail = true
				}
			}
			testing.expect(t, title && detail && arrow && ring)
			rl.BeginDrawing()
			rl.BeginMode2D({zoom = UI_ZOOM})
			render_nendo(commands)
			rl.EndMode2D()
			rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-nav-%s-%d.png", locale, variation))
			rl.EndDrawing()
		}
	}
}
