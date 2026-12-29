package main

import "base:runtime"
import "core:os"
import "core:testing"
import "core:text/edit"
import "nendo"
import rl "sdlrl"

@(test)
chat_density :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	home, err := os.make_directory_temp("", "wn-density-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	settings_test_dir, data_home = home, home
	if !testing.expect_value(t, os.make_directory_all(config_dir()), nil) {return}
	legacy := `{"prefs":{"zoom_pct":120,"body_font":2}}`
	if !testing.expect_value(t, os.write_entire_file(settings_path(), transmute([]u8)legacy), nil) {
		return
	}

	rl.InitWindow(1920, 1080, "Chat density")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1920, 1080})
	defer delete(memory)
	ui := Ui_State{row_menu = -1, member_menu = -1, selected_contact = -1}
	load_settings(&ui, .Preferences)
	testing.expect_value(t, ui.prefs.density, 0)
	apply_zoom(&ui)
	refresh_ui_scale()
	nendo.set_dimensions({1920 / UI_ZOOM, 1080 / UI_ZOOM})
	ui.prefs.reduce_motion = true
	ui.prefs.recent_chats = true
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "test", title = "Marmot meadow"})
	body := "Where are the snacks?"
	append(&ui.messages, Msg_Ui{id = "one", sender = "Pip", body = body, blocks = parse_md_text(body)})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	zoom, size := UI_ZOOM, BODY_FS
	standard := chat_row_height()
	archive := archive_row_height()
	previous: f32
	for i in 0 ..< 3 {
		settings_open(&ui, nil, .Appearance, anchor = "RowDensity")
		gallery_frames(&ui)
		ui.messages[0].row_measure = {400, 1, 1, 20}
		gallery_click(&ui, nendo.id("Density", u32(i)))
		testing.expect_value(t, ui.prefs.density, i - 1)
		settings_leave(&ui)
		testing.expect(t, ui.messages[0].row_measure == {})
		for _ in 0 ..< 3 {build_layout(&ui, 0)}
		row := nendo.element(nendo.id("ChatRow", 0))
		msg := nendo.element(nendo.id("MsgRow", 0))
		testing.expect(t, row.found && msg.found)
		testing.expect_value(t, row.rect.height, standard + 8 * f32(i - 1))
		testing.expect_value(t, archive_row_height(), archive + 8 * f32(i - 1))
		testing.expect(t, msg.rect.height > previous)
		previous = msg.rect.height
		testing.expect(t, UI_ZOOM == zoom && BODY_FS == size)
		settings_stop(&ui)
		loaded: Ui_State
		load_settings(&loaded, .Preferences)
		testing.expect_value(t, loaded.prefs.density, i - 1)
		testing.expect(t, loaded.prefs.zoom_pct == 120 && loaded.prefs.body_font == 2)
	}

	set_locale("en")
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	settings_open(&ui, nil, .Notifications)
	gallery_frames(&ui)
	for ch in "Interface density" {rl.PushChar(ch)}
	settings_search_field(&ui)
	gallery_frames(&ui)
	for key in ([2]rl.KeyboardKey{.DOWN, .ENTER}) {
		rl.PushKey(key, true)
		handle_settings(&ui, nil)
		rl.PushKey(key, false)
	}
	testing.expect_value(t, ui.settings_section, Settings_Section.Appearance)
	testing.expect_value(t, ui.settings_anchor, "RowDensity")
	gallery_frames(&ui)
	testing.expect_value(t, kb_focus, "Density0")
	testing.expect(t, nendo.element(nendo.id("Density", 0)).found)
}
