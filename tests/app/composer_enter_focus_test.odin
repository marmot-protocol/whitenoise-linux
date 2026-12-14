package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import sdl "vendor:sdl3"

import marmot "../marmot"
import rl "sdlrl"

@(test)
composer_enter_stays_with_initial_focus :: proc(t: ^testing.T) {
	if !test_isolated("composer_enter_stays_with_initial_focus") {return}
	context.allocator = runtime.default_context().allocator
	home, err := os.make_directory_temp("", "wn-composer-focus-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	settings_test_dir = home
	rl.InitWindow(900, 700, "Composer focus")
	defer rl.CloseWindow()
	memory: []u8
	init_layout(&memory, 2048, {900, 700})
	defer delete(memory)
	ui := Ui_State {
		page        = .Chats,
		account_ref = "fixture",
		focus       = .Filter,
		row_menu    = -1,
		member_menu = -1,
	}
	ui.prefs.enter_inserts_newline = true
	append(&ui.chats, Chat_Row_Ui{group_id = "first"}, Chat_Row_Ui{group_id = "second"})
	append(
		&ui.rail_rows,
		Inbox_Row{key = "first", index = 0},
		Inbox_Row{key = "second", index = 1},
	)
	ui.drafts[strings.clone("fixture:second")] = strings.clone("draft in the second chat")
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		for &pending in ui.pending {free_pending(&pending)}
		for key, text in ui.drafts {delete(key); delete(text)}
		delete(ui.pending); delete(ui.compose); delete(ui.chats); delete(ui.rail_rows)
		delete(ui.drafts); delete(ui.prefs.last_chat)
	}

	submit_mod :: sdl.KMOD_LGUI when ODIN_OS == .Darwin else sdl.KMOD_LCTRL
	for key in ([3]sdl.KeyboardEvent{{type = .KEY_DOWN, scancode = .LCTRL, mod = sdl.KMOD_LCTRL}, {type = .KEY_DOWN, scancode = .KP_ENTER, mod = submit_mod}, {type = .KEY_DOWN, scancode = .TAB, mod = sdl.KMOD_LCTRL}}) {
		event := sdl.Event {
			key = key,
		}
		testing.expect(t, sdl.PushEvent(&event))
	}
	rl.WindowShouldClose(composer_enter = composer_owns_enter(&ui))
	inbox_shortcuts(&ui, nil)
	if !testing.expect_value(t, ui.selected, 1) {return}
	if !testing.expect_value(t, ui.focus, Focus.Compose) {return}
	client: marmot.Client
	handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "draft in the second chat")
	testing.expect_value(t, len(ui.pending), 0)
}
