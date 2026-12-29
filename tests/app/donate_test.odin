package main

import "base:runtime"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
donate_settings :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Donate")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}
	ui := Ui_State{page = .Settings, selected = -1}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; kb_focus = ""}
	defer delete(ui.settings_search)
	for width in ([]i32{1024, 360}) {
		rl.SetWindowSize(width, 700)
		nendo.set_dimensions({f32(width), 700})
		settings_open(&ui, nil, .Help)
		for _ in 0 ..< 3 {settings_test_frame(&ui)}
		row := nendo.id("SettingsDonate")
		if !testing.expect(t, nendo.element(row).found) {continue}
		settings_test_point(row)
		settings_test_release(&ui)
		for _ in 0 ..< 3 {settings_test_frame(&ui)}
		testing.expect(t, ui.settings_section == .Donate && !ui.link_open)
		testing.expect(t, nendo.element(nendo.id("SettingsBack")).found)
		testing.expect(t, nendo.element(nendo.id("DonateHistory")).found)
		button := nendo.element(nendo.id("DonateOpen"))
		testing.expect(t, button.found && button.rect.x + button.rect.width <= f32(width))
		settings_test_point(nendo.id("DonateOpen"))
		settings_test_release(&ui)
		testing.expect(t, ui.link_open)
		testing.expect_value(t, ui.link_url, "https://ipf.dev/donate/")
		close_link_prompt(&ui)
		settings_back(&ui)
		settings_test_frame(&ui)
		testing.expect(t, ui.settings_section == .Help && nendo.element(row).found)
		testing.expect_value(t, kb_focus, "SettingsDonate")

		matches: [len(SETTINGS_TASKS)]int
		query := tap_size() ? "support" : "shortcuts"
		anchor := tap_size() ? "SettingsSupport" : "RowShortcuts"
		append(&ui.settings_search, ..transmute([]u8)query)
		for index in settings_results(&ui, matches[:]) {
			if SETTINGS_TASKS[index].anchor != anchor {continue}
			settings_open_result(&ui, nil, index)
			break
		}
		testing.expect(t, ui.settings_search_return == .Help)
		for _ in 0 ..< 3 {settings_test_frame(&ui)}
		settings_test_point(row)
		settings_test_release(&ui)
		for _ in 0 ..< 3 {settings_test_frame(&ui)}
		testing.expect(t, nendo.element(nendo.id("DonateOpen")).found)
		testing.expect_value(t, settings_flash_id, "")
		settings_test_point(nendo.id("SettingsBack"))
		settings_test_release(&ui)
		for _ in 0 ..< 3 {settings_test_frame(&ui)}
		testing.expect(t, ui.settings_section == .Help && nendo.element(row).found)
		testing.expect_value(t, kb_focus, "SettingsDonate")
		settings_open(&ui, nil, .Help)
		append(&ui.settings_search, ..transmute([]u8)string("lightning"))
		results := settings_results(&ui, matches[:])
		if !testing.expect(t, len(results) > 0) {continue}
		settings_open_result(&ui, nil, results[0])
		settings_test_frame(&ui)
		testing.expect(t, ui.settings_section == .Donate && !ui.link_open)
		testing.expect_value(t, kb_focus, "DonateOpen")
		rl.PushKey(.ENTER, true)
		handle_settings(&ui, nil)
		rl.PushKey(.ENTER, false)
		testing.expect(t, ui.link_open)
		testing.expect_value(t, ui.link_url, "https://ipf.dev/donate/")
		close_link_prompt(&ui)
		settings_back(&ui)
		testing.expect_value(t, ui.focus, Focus.SettingsSearch)
	}
}
