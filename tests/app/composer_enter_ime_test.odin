package main

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:text/edit"
import sdl "vendor:sdl3"

import marmot "../marmot"
import rl "sdlrl"

@(test)
composer_enter_ime_and_edit :: proc(t: ^testing.T) {
	if !test_isolated("composer_enter_ime_and_edit") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 700, "Composer IME")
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
	append(&ui.chats, Chat_Row_Ui{group_id = "group"})
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		clear_edit_target(&ui)
		for &pending in ui.pending {free_pending(&pending)}
		delete(ui.pending); delete(ui.compose); delete(ui.chats); delete(ui.drafts)
	}

	shortcut :: sdl.KMOD_LGUI when ODIN_OS == .Darwin else sdl.KMOD_LCTRL
	enter :: proc(t: ^testing.T, mods: sdl.Keymod) {
		event: sdl.Event
		event.type, event.key.scancode, event.key.mod = .KEY_DOWN, .RETURN, mods
		testing.expect(t, sdl.PushEvent(&event))
	}
	for newline in ([]bool{false, true}) {
		ui.prefs.enter_inserts_newline = newline
		ed_set(&ui, &ui.compose, "draft ")
		event: sdl.Event
		event.type, event.edit.text = .TEXT_EDITING, "か"
		testing.expect(t, sdl.PushEvent(&event))
		rl.WindowShouldClose()
		enter(t, {})
		rl.WindowShouldClose(composer_enter = true); handle_chat(&ui, &client)
		testing.expect_value(t, string(ui.compose[:]), "draft ")

		enter(t, newline ? shortcut : {})
		event.type, event.text.text = .TEXT_INPUT, "漢"
		testing.expect(t, sdl.PushEvent(&event))
		rl.WindowShouldClose(composer_enter = true); handle_chat(&ui, &client)
		testing.expect_value(t, string(ui.compose[:]), "draft 漢")
		testing.expect_value(t, len(ui.pending), 0)
	}

	ui.editing = strings.clone("message")
	ui.drafts["fixture:group"] = "draft before edit"
	ed_set(&ui, &ui.compose, "")
	enter(t, {})
	rl.WindowShouldClose(composer_enter = true); handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "\n")
	testing.expect_value(t, ui.editing, "message")
	enter(t, shortcut)
	rl.WindowShouldClose(composer_enter = true); handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "draft before edit")
	testing.expect_value(t, ui.editing, "")
	testing.expect_value(t, len(ui.pending), 0)

	ui.prefs.enter_inserts_newline = false
	commit: sdl.Event
	commit.type, commit.key.scancode = .KEY_DOWN, .KP_ENTER
	testing.expect(t, sdl.PushEvent(&commit))
	frame_wake()
	commit.type, commit.text.text = .TEXT_INPUT, "字"
	testing.expect(t, sdl.PushEvent(&commit))
	rl.WindowShouldClose(composer_enter = true); handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "draft before edit字")
	testing.expect_value(t, len(ui.pending), 0)
	ed_set(&ui, &ui.compose, "draft before edit")

	touch: sdl.Event
	touch.type, touch.button.which, touch.button.button = .MOUSE_BUTTON_DOWN, sdl.TOUCH_MOUSEID, 1
	testing.expect(t, sdl.PushEvent(&touch))
	rl.WindowShouldClose()
	enter(t, {})
	rl.WindowShouldClose(composer_enter = true); handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "draft before edit\n")
	testing.expect_value(t, len(ui.pending), 0)
}
