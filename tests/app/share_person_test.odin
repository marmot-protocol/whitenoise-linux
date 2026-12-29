package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:text/edit"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
composer_share_person :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(420, 600, "Share a profile")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {420, 600})
	defer delete(memory)
	ui := Ui_State {
		account_ref         = "offline",
		row_menu            = -1,
		member_menu         = -1,
		selected_contact    = -1,
		focus               = .Compose,
		mention_dismissed   = -1,
		shortcode_dismissed = -1,
	}
	client: marmot.Client
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "fixture", title = "Chat"})
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		clear_edit_target(&ui)
		delete(ui.accounts); delete(ui.chats); delete(ui.contacts); delete(ui.compose)
		delete(ui.rail_rows)
		for &pending in ui.pending {free_pending(&pending)}
		delete(ui.pending)
		g_ui, g_prefs = nil, nil
		forced_press, forced_release = false, false
	}
	g_ui, g_prefs = &ui, &ui.prefs
	alice := strings.repeat("1", 64, context.temp_allocator)
	bob := strings.repeat("2", 64, context.temp_allocator)
	npub := hex_npub(alice)
	defer delete(npub)
	other := hex_npub(bob)
	defer delete(other)
	append(&ui.contacts, Contact_Ui{id_hex = bob, name = "Bob", npub = other})
	append(&ui.contacts, Contact_Ui{id_hex = alice, name = "Alice", npub = npub})
	ed_set(&ui, &ui.compose, "/per")
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	press_composer_enter(t); handle_chat(&ui, &client)
	if !testing.expect(t, ui.slash.people && len(ui.compose) == 0) {return}
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	press_composer_enter(t, code = .DOWN); handle_chat(&ui, &client)
	row := nendo.element(ui.slash.profile)
	if !testing.expect(
		t,
		row.found && row.rect.width > 0 && row.rect.x + row.rect.width <= 420,
	) {return}
	ui.contacts[0], ui.contacts[1] = ui.contacts[1], ui.contacts[0]
	press_composer_enter(t); handle_chat(&ui, &client)
	body := string(ui.compose[:])
	testing.expect_value(t, body, fmt.tprintf("nostr:%s ", npub))
	end, key, ok := mention_at(body, 0)
	testing.expect(t, ok && end == len(body) - 1 && key == alice)
	testing.expect(t, !slash_open(&ui) && len(ui.pending) == 0)

	// No signed-in account matches the fixture, so submission stays local.
	press_composer_enter(t); handle_chat(&ui, &client)
	if !testing.expect_value(t, len(ui.pending), 1) {return}
	testing.expect_value(t, ui.pending[0].body, fmt.tprintf("nostr:%s ", npub))
	testing.expect_value(t, ui.pending[0].group_id, "fixture")

	ed_set(&ui, &ui.compose, "/person")
	testing.expect(t, handle_slash_menu(&ui, len(ui.compose)))
	press_composer_enter(t, code = .ESCAPE); handle_chat(&ui, &client)
	testing.expect(t, !slash_open(&ui) && len(ui.compose) == 0 && len(ui.pending) == 1)

	rl.WindowShouldClose()
	ed_set(&ui, &ui.compose, "/person")
	testing.expect(t, handle_slash_menu(&ui, len(ui.compose)))
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	point := nendo.Vector2{row.rect.x + 12, row.rect.y + row.rect.height / 2}
	nendo.set_pointer(point, .Down)
	forced_press = true
	build_layout(&ui, 0)
	nendo.set_pointer(point, .Up)
	forced_press, forced_release = false, true
	testing.expect(t, handle_slash_menu(&ui, -1))
	testing.expect_value(t, string(ui.compose[:]), fmt.tprintf("nostr:%s ", npub))
	testing.expect_value(t, len(ui.pending), 1)
}
