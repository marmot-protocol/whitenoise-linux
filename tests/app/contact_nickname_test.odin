package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "nendo"
import rl "sdlrl"
import sdl "vendor:sdl3"

@(test)
contact_nickname_explicit_save :: proc(t: ^testing.T) {
	if !test_isolated("contact_nickname_explicit_save") {return}
	context.allocator = runtime.default_context().allocator
	home, err := os.make_directory_temp("", "wn-nickname-*", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(home)
	settings_test_dir = home
	defer settings_test_dir = ""
	rl.InitWindow(1024, 700, "Contact nickname")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes(); apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer delete(memory)
	ui := Ui_State {
		account_ref      = "self",
		page             = .Contacts,
		selected         = -1,
		selected_contact = 0,
		row_menu         = -1,
		member_nick      = -1,
		member_menu      = -1,
	}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer {
		contact_nickname_close(&ui)
		reset_profile_view(&ui)
		edit.destroy(&ui.ed)
		settings_stop(&ui)
		delete(ui.accounts); delete(ui.contacts); delete(ui.rail_rows); delete(ui.sidebar_filter)
		for key, nick in ui.nicknames {delete(key); delete(nick)}
		delete(ui.nicknames)
		g_ui, g_prefs = nil, nil
	}
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.contacts, Contact_Ui{id_hex = "alice", name = "Alice"})
	ui.nicknames[strings.clone("alice")] = strings.clone("Al")
	client: marmot.Client
	point :: proc(t: ^testing.T, id: nendo.Id) -> (nendo.Vector2, bool) {
		box := nendo.element(id)
		if !testing.expect(t, box.found) {return {}, false}
		r := box.rect
		return {r.x + r.width / 2, r.y + r.height / 2}, true
	}
	button_event :: proc(t: ^testing.T, at: nendo.Vector2, down: bool) {
		event: sdl.Event
		event.type = down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP
		event.button.button, event.button.down = 1, down
		event.button.x, event.button.y = at.x, at.y
		testing.expect(t, sdl.PushEvent(&event))
	}
	motion_event :: proc(t: ^testing.T, at: nendo.Vector2) {
		event: sdl.Event
		event.type = .MOUSE_MOTION
		event.motion.x, event.motion.y = at.x, at.y
		testing.expect(t, sdl.PushEvent(&event))
	}
	gesture :: proc(
		t: ^testing.T,
		ui: ^Ui_State,
		client: ^marmot.Client,
		from, to: nendo.Id,
		same_poll := false,
		down_motion: nendo.Id = {},
		up_motion: nendo.Id = {},
	) {
		build_layout(ui, 0)
		start, start_ok := point(t, from)
		end, end_ok := point(t, to)
		if !start_ok || !end_ok {return}
		rl.WindowShouldClose()
		button_event(t, start, true)
		if same_poll {
			button_event(t, end, false)
		} else {
			if down_motion.id != 0 {
				at, ok := point(t, down_motion)
				if !ok {return}
				motion_event(t, at)
				start = at
			}
			rl.WindowShouldClose()
			nendo.set_pointer(start, .Down)
			anim_tick(1.0 / 60)
			contact_nickname_sample_click(ui)
			handle_pages(ui, client)
			button_event(t, end, false)
		}
		if up_motion.id != 0 {
			at, ok := point(t, up_motion)
			if !ok {return}
			motion_event(t, at)
			end = at
		}
		rl.WindowShouldClose()
		nendo.set_pointer(end, .Up)
		anim_tick(1.0 / 60)
		contact_nickname_sample_click(ui)
		handle_pages(ui, client)
		rl.WindowShouldClose()
		// The first idle frame after a release ends the field's drag capture.
		text_drag = nil
	}
	click :: proc(t: ^testing.T, ui: ^Ui_State, client: ^marmot.Client, id: nendo.Id) {
		gesture(t, ui, client, id, id)
	}
	open :: proc(t: ^testing.T, ui: ^Ui_State, client: ^marmot.Client) -> bool {
		click(t, ui, client, nendo.id("NickBox"))
		return testing.expect_value(t, ui.focus, Focus.ContactNick)
	}
	key :: proc(ui: ^Ui_State, client: ^marmot.Client, k: rl.KeyboardKey) {
		rl.PushKey(k, true); handle_pages(ui, client); rl.PushKey(k, false)
	}

	if !open(t, &ui, &client) {return}
	ed_set(&ui, &ui.contact_nick_input, "Unsaved")
	avatar, save, cancel :=
		nendo.id("ContactHeroAvatar"), nendo.id("NickSave"), nendo.id("NickCancel")
	gesture(t, &ui, &client, avatar, save)
	gesture(t, &ui, &client, avatar, save, down_motion = save)
	gesture(t, &ui, &client, save, avatar, up_motion = save)
	gesture(t, &ui, &client, avatar, save, same_poll = true)
	gesture(t, &ui, &client, save, cancel)
	key(&ui, &client, .ENTER)
	testing.expect_value(t, ui.nicknames["alice"], "Al")

	// The click is above Save in the visible frame. Scrolling moves Save
	// under the event before handle_pages runs.
	build_layout(&ui, 0)
	at, save_found := point(t, save)
	if !save_found {return}
	owner := nendo.scroll(nendo.id("ContactPage"))
	if !testing.expect(t, owner.found) {return}
	offset := f32(24)
	at.y -= offset
	rl.WindowShouldClose()
	button_event(t, at, true)
	button_event(t, at, false)
	cursor := at + nendo.Vector2{1, 0}
	motion_event(t, cursor)
	rl.WindowShouldClose()
	nendo.set_pointer(cursor, .Up)
	if !testing.expect(t, nendo.pointer_target_at(at, []nendo.Id{save}) == {}) {return}
	anim_tick(1.0 / 60)
	contact_nickname_sample_click(&ui)
	owner.position.y -= offset
	build_layout(&ui, 0)
	if !testing.expect(t, nendo.pointer_target_at(at, []nendo.Id{save}) == save) {return}
	handle_pages(&ui, &client)
	rl.WindowShouldClose()
	owner.position.y = 0
	text_drag = nil
	testing.expect_value(t, ui.nicknames["alice"], "Al")
	click(t, &ui, &client, cancel)
	if !open(t, &ui, &client) {return}
	testing.expect_value(t, string(ui.contact_nick_input[:]), "Al")
	ed_set(&ui, &ui.contact_nick_input, "  Ally  ")
	gesture(t, &ui, &client, save, save, same_poll = true, up_motion = avatar)
	testing.expect_value(t, ui.nicknames["alice"], "Ally")

	if !open(t, &ui, &client) {return}
	ed_set(&ui, &ui.contact_nick_input, "Al")
	gesture(t, &ui, &client, save, save, down_motion = nendo.id("NickBox"))
	testing.expect_value(t, ui.nicknames["alice"], "Al")

	if !open(t, &ui, &client) {return}
	ed_set(&ui, &ui.contact_nick_input, "Left behind")
	click(t, &ui, &client, nendo.id("Nav", u32(Page.Chats)))
	testing.expect_value(t, ui.page, Page.Chats)
	testing.expect_value(t, ui.nicknames["alice"], "Al")

	ui.peer_hex, ui.peer_name = "bob", "Bob"
	view_peer_profile(&ui, nil)
	if !open(t, &ui, &client) {return}
	testing.expect_value(t, string(ui.contact_nick_input[:]), "")
	ed_set(&ui, &ui.contact_nick_input, "Bobby")
	key(&ui, &client, .ENTER)
	testing.expect_value(t, ui.nicknames["bob"], "Bobby")
	if !open(t, &ui, &client) {return}
	ed_set(&ui, &ui.contact_nick_input, "Unsaved")
	key(&ui, &client, .ESCAPE)
	if !open(t, &ui, &client) {return}
	testing.expect_value(t, string(ui.contact_nick_input[:]), "Bobby")
	ed_set(&ui, &ui.contact_nick_input, "   ")
	key(&ui, &client, .ENTER)
	testing.expect(t, "bob" not_in ui.nicknames)

	if !open(t, &ui, &client) {return}
	ed_set(&ui, &ui.contact_nick_input, "Wrong person")
	ui.peer_hex = "alice"
	view_peer_profile(&ui, nil)
	key(&ui, &client, .ENTER)
	testing.expect(t, "bob" not_in ui.nicknames)
	testing.expect_value(t, ui.nicknames["alice"], "Al")

	if !open(t, &ui, &client) {return}
	ed_set(&ui, &ui.contact_nick_input, "Going back")
	phone_back_action(&ui)
	testing.expect_value(t, ui.nicknames["alice"], "Al")
	_, found := shown_contact(&ui)
	testing.expect(t, !found)
}
