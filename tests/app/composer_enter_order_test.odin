package main

import "base:runtime"
import "core:testing"
import "core:text/edit"
import sdl "vendor:sdl3"

import marmot "../marmot"
import rl "sdlrl"

@(private)
press_composer_enter :: proc(
	t: ^testing.T,
	mods: sdl.Keymod = {},
	code: sdl.Scancode = .RETURN,
	repeat := false,
) {
	event: sdl.Event
	event.type, event.key.scancode, event.key.mod, event.key.repeat = .KEY_DOWN, code, mods, repeat
	testing.expect(t, sdl.PushEvent(&event))
	event.type, event.key.mod, event.key.repeat = .KEY_UP, {}, false
	testing.expect(t, sdl.PushEvent(&event))
	rl.WindowShouldClose(composer_enter = true)
}

@(test)
composer_enter_orders_submission_and_navigation :: proc(t: ^testing.T) {
	if !test_isolated("composer_enter_orders_submission_and_navigation") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 700, "Composer key order")
	defer rl.CloseWindow()
	memory: []u8
	init_layout(&memory, 2048, {900, 700})
	defer delete(memory)
	ui := Ui_State {
		account_ref = "fixture",
		row_menu    = -1,
		member_menu = -1,
	}
	client: marmot.Client
	append(&ui.chats, Chat_Row_Ui{group_id = "first"}, Chat_Row_Ui{group_id = "second"})
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		for &pending in ui.pending {free_pending(&pending)}
		delete(ui.pending); delete(ui.compose); delete(ui.chats)
	}

	ui.prefs.enter_inserts_newline = true
	ed_insert(&ui, &ui.compose, "firstsecond")
	ui.ed.selection = {5, 5}
	submit_mod :: sdl.KMOD_LGUI when ODIN_OS == .Darwin else sdl.KMOD_LCTRL
	for key in ([4]sdl.KeyboardEvent{{type = .KEY_DOWN, scancode = .RETURN}, {type = .KEY_DOWN, scancode = .KP_ENTER, mod = submit_mod}, {type = .KEY_DOWN, scancode = .LCTRL, mod = sdl.KMOD_LCTRL}, {type = .KEY_DOWN, scancode = .TAB, mod = sdl.KMOD_LCTRL}}) {
		event := sdl.Event {
			key = key,
		}
		testing.expect(t, sdl.PushEvent(&event))
	}

	rl.WindowShouldClose(composer_enter = true)
	testing.expect(t, !rl.IsKeyPressed(.TAB))
	handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "first\nsecond")
	testing.expect_value(t, len(ui.pending), 0)

	rl.WindowShouldClose(composer_enter = true)
	testing.expect(t, !rl.IsKeyPressed(.TAB))
	handle_chat(&ui, &client)
	if !testing.expect_value(t, len(ui.pending), 1) {return}
	testing.expect_value(t, ui.pending[0].group_id, "first")
	testing.expect_value(t, ui.pending[0].body, "first\nsecond")

	rl.WindowShouldClose(composer_enter = true)
	testing.expect(t, ctrl_down() && rl.IsKeyPressed(.TAB), "chat navigation must not be dropped")
	ui.selected = 1
	ed_set(&ui, &ui.compose, "other chat's draft")
	handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "other chat's draft")
	testing.expect_value(t, len(ui.pending), 1)
}
