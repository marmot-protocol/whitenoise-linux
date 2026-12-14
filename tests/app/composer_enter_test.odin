package main

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:text/edit"
import sdl "vendor:sdl3"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
composer_enter_modes :: proc(t: ^testing.T) {
	if !test_isolated("composer_enter_modes") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 700, "Composer Enter")
	defer rl.CloseWindow()
	memory: []u8
	init_layout(&memory, 2048, {900, 700})
	defer delete(memory)
	nendo.begin()
	if nendo.box(nendo.id("ComposeClip"))({width = nendo.fixed(80), height = nendo.fixed(20)}) {}
	nendo.end(0)
	ui := Ui_State {
		account_ref         = "fixture",
		row_menu            = -1,
		member_menu         = -1,
		mention_dismissed   = -1,
		shortcode_dismissed = -1,
	}
	client: marmot.Client
	append(&ui.chats, Chat_Row_Ui{group_id = "fixture"})
	member := Member_Ui {
		name   = "Alice",
		id_hex = "1111111111111111111111111111111111111111111111111111111111111111",
	}
	append(&ui.members, member)
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		clear_edit_target(&ui)
		for &pending in ui.pending {free_pending(&pending)}
		delete(ui.pending); delete(ui.compose); delete(ui.chats); delete(ui.members)
		delete(ui.mention_cands); delete(ui.shortcode_cands)
	}
	shortcut :: sdl.KMOD_LGUI when ODIN_OS == .Darwin else sdl.KMOD_LCTRL
	npub := hex_npub(member.id_hex)
	defer delete(npub)
	mention := strings.concatenate({"@", npub, " "}, context.temp_allocator)
	for newline in ([]bool{false, true}) {
		ui.prefs.enter_inserts_newline = newline
		for token in ([]string{"/shru", "@Ali", ":marmot_wave"}) {
			ed_set(&ui, &ui.compose, token)
			before := len(ui.pending)
			press_composer_enter(t); handle_chat(&ui, &client)
			switch token {
			case "/shru":
				testing.expect(t, strings.contains(string(ui.compose[:]), "(ツ)"))
			case "@Ali":
				testing.expect_value(t, string(ui.compose[:]), mention)
			case ":marmot_wave":
				testing.expect_value(t, string(ui.compose[:]), ":marmot_wave: ")
			}
			testing.expect_value(t, len(ui.pending), before)
		}
		ed_set(&ui, &ui.compose, "message")
		for mods in ([]sdl.Keymod{sdl.KMOD_LALT, shortcut | sdl.KMOD_LSHIFT, shortcut | sdl.KMOD_RALT}) {
			press_composer_enter(t, mods); handle_chat(&ui, &client)
			testing.expect_value(t, string(ui.compose[:]), "message")
		}
		press_composer_enter(t, repeat = true); handle_chat(&ui, &client)
		testing.expect_value(t, string(ui.compose[:]), "message")
		press_composer_enter(t, sdl.KMOD_RSHIFT); handle_chat(&ui, &client)
		testing.expect_value(t, string(ui.compose[:]), "message\n")
		if newline {
			ed_set(&ui, &ui.compose, "@nobody")
			press_composer_enter(t); handle_chat(&ui, &client)
			testing.expect_value(t, string(ui.compose[:]), "@nobody\n")
			ed_set(&ui, &ui.compose, "@Ali")
		}
		press_composer_enter(t, newline ? shortcut : {}, newline ? .KP_ENTER : .RETURN)
		handle_chat(&ui, &client)
		if !testing.expect_value(t, len(ui.pending), newline ? 2 : 1) {return}
		testing.expect_value(
			t,
			ui.pending[len(ui.pending) - 1].body,
			newline ? "@Ali" : "message\n",
		)
	}
	ui.picker_open = true
	ed_set(&ui, &ui.compose, "draft")
	press_composer_enter(t, shortcut); handle_chat(&ui, &client)
	ui.picker_open = false
	testing.expect_value(t, string(ui.compose[:]), "draft")
	ui.focus = .Filter
	press_composer_enter(t, shortcut); handle_chat(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "draft")
}
