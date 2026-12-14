package main

import "base:runtime"
import "core:testing"
import "core:text/edit"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
message_details_menu_and_observed_status :: proc(t: ^testing.T) {
	if !test_isolated("message_details_menu_and_observed_status") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(360, 640, "Message details")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes(); apply_theme(0, 0); init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {360, 640})
	defer {nendo.set_context(nil); delete(memory)}
	ui := Ui_State {
		account_ref = "0000000000000000000000000000000000000000000000000000000000000001",
		page = .Chats,
		row_menu = -1,
		member_menu = -1,
		prefs = default_prefs(),
	}
	ui.prefs.reduce_motion = true
	append(&ui.accounts, Account_Row_Ui{id_hex = ui.account_ref, name = "Test profile"})
	append(&ui.chats, Chat_Row_Ui{group_id = "group", title = "Details test"})
	edit.init(&ui.ed, context.allocator, context.allocator)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		message_details_clear(&ui); close_msg_menu(&ui)
		edit.destroy(&ui.ed)
		delete(ui.accounts); delete(ui.chats); delete(ui.ctx_items)
		delete(ui.messages_group); delete(ui.messages_account)
		for msg in ui.messages {message_free(msg)}
		delete(ui.messages)
		messages_collect()
		profile_session_clear()
	}

	layout :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		commands: []nendo.Render_Command
		for _ in 0 ..< 3 {anim_tick(1.0 / 60); commands = build_layout(ui, 0)}
		return commands
	}
	shows :: proc(commands: []nendo.Render_Command, text: string, in_details := false) -> bool {
		for cmd in commands {
			if cmd.kind == .Text && cmd.text.text == text && (!in_details || cmd.z == 11) {return true}
		}
		return false
	}

	rows := [?]marmot.Timeline_Message_Record {
		{
			kind = KIND_CHAT_MESSAGE, group_id_hex = "group", message_id_hex = "incoming",
			direction = "received", plaintext = "First message", timeline_at = 1746835200,
			received_at = 1746835500, source_message_id_hex = "incoming-source",
		},
		{
			kind = KIND_CHAT_MESSAGE, group_id_hex = "group", message_id_hex = "outgoing",
			direction = "sent", plaintext = "Second message", timeline_at = 1746835240,
		},
	}
	page := marmot.Timeline_Page{messages = raw_data(rows[:]), messages_len = len(rows)}
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	open_msg_menu(&ui, "incoming", .Button, "group")
	commands := layout(&ui)
	testing.expect(t, shows(commands, "Message details"), "regular menu includes the readable view")
	testing.expect(t, !shows(commands, "View raw event"), "regular menu has no raw event")
	ui.prefs.dev_mode = true
	commands = layout(&ui)
	testing.expect(t, shows(commands, "Message details") && shows(commands, "View raw event"), "developer mode has both choices")
}
