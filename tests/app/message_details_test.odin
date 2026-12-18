package main

import "base:runtime"
import "core:testing"
import "core:text/edit"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
message_details_menu_and_observed_status :: proc(t: ^testing.T) {
	if !test_isolated() {return}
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
		page        = .Chats,
		row_menu    = -1,
		member_menu = -1,
		prefs       = default_prefs(),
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
			if cmd.kind == .Text &&
			   cmd.text.text == text &&
			   (!in_details || cmd.z == 11) {return true}
		}
		return false
	}
	key :: proc(ui: ^Ui_State, k: rl.KeyboardKey) {
		rl.WindowShouldClose()
		rl.PushKey(k, true)
		if ui.ctx_open {handle_ctx_menu(ui, nil)} else {handle_message_details(ui)}
		rl.PushKey(k, false)
	}
	open_details :: proc(ui: ^Ui_State, id: string) {
		ui.timeline_focus = {
			id = message_more_id(id, "group"),
		}
		open_msg_menu(ui, id, .Keyboard, "group")
		layout(ui)
		for _ in 0 ..< len(ui.ctx_items) {
			if ui.ctx_focus == nendo.id("CtxDetails").id {break}
			key(ui, .DOWN)
			layout(ui)
		}
		key(ui, .ENTER)
	}

	rows := [?]marmot.Timeline_Message_Record {
		{
			kind = KIND_CHAT_MESSAGE,
			group_id_hex = "group",
			message_id_hex = "incoming",
			direction = "received",
			plaintext = "First message",
			timeline_at = 1746835200,
			received_at = 1746835500,
			source_message_id_hex = "incoming-source",
		},
		{
			kind = KIND_CHAT_MESSAGE,
			group_id_hex = "group",
			message_id_hex = "outgoing",
			direction = "sent",
			plaintext = "Second message",
			timeline_at = 1746835240,
		},
	}
	page := marmot.Timeline_Page {
		messages     = raw_data(rows[:]),
		messages_len = len(rows),
	}
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	open_msg_menu(&ui, "incoming", .Button, "group")
	commands := layout(&ui)
	testing.expect(
		t,
		shows(commands, "Message details"),
		"regular menu includes the readable view",
	)
	testing.expect(t, !shows(commands, "View raw event"), "regular menu has no raw event")
	ui.prefs.dev_mode = true
	commands = layout(&ui)
	testing.expect(
		t,
		shows(commands, "Message details") && shows(commands, "View raw event"),
		"developer mode has both choices",
	)
	ui.prefs.dev_mode = false

	open_details(&ui, "incoming")
	commands = layout(&ui)
	sent := date_clock_text(local_time(rows[0].timeline_at), .Show, context.temp_allocator)
	testing.expect(
		t,
		shows(commands, "Sent", true) && shows(commands, sent, true),
		"uses send time, not the observation time",
	)
	testing.expect(
		t,
		!shows(commands, "Last edited", true),
		"an unedited message has no edit time",
	)
	testing.expect(
		t,
		!shows(commands, "Delivery status", true),
		"a received event is not an outgoing receipt",
	)
	panel := nendo.element(nendo.id("MessageDetailsModal")).rect
	testing.expect(
		t,
		panel.x >= 0 &&
		panel.x + panel.width <= 360 &&
		panel.y >= 0 &&
		panel.y + panel.height <= 640,
	)
	key(&ui, .ESCAPE)
	testing.expect(t, !modal_open(&ui), "Escape closes the details")
	testing.expect_value(t, ui.timeline_focus.id.id, message_more_id("incoming", "group").id)

	item := marmot.Agent_Item {
		version = 2,
		title   = "An agent item",
	}
	rows[0].kind, rows[0].agent_item, rows[0].agent_item_first_event_missing =
		KIND_AGENT_ITEM, &item, true
	timeline_apply(nil, &ui, &page)
	layout(&ui)
	open_details(&ui, "incoming")
	commands = layout(&ui)
	testing.expect(t, shows(commands, "The original send time is unknown.", true))
	testing.expect(t, !shows(commands, sent, true), "the first held edit is not the send time")
	key(&ui, .ENTER)
	testing.expect(t, !modal_open(&ui), "the focused Close control also responds to Enter")

	open_details(&ui, "outgoing")
	commands = layout(&ui)
	testing.expect(
		t,
		shows(commands, "Relay delivery pending", true),
		"a local send with no publication is pending",
	)
	latest := marmot.Timeline_Edit_Summary {
		edit_count = 2,
		edited_at  = rows[1].timeline_at + 10,
	}
	rows[1].edit = &latest
	rows[1].source_message_id_hex = "published-event"
	timeline_apply(nil, &ui, &page)
	commands = layout(&ui)
	original := date_clock_text(local_time(rows[1].timeline_at), .Show, context.temp_allocator)
	edited := date_clock_text(local_time(latest.edited_at), .Show, context.temp_allocator)
	testing.expect(t, shows(commands, original, true), "editing preserves the original send time")
	testing.expect(t, shows(commands, "Last edited", true) && shows(commands, edited, true))
	testing.expect(
		t,
		shows(commands, "Accepted by a relay", true) &&
		!shows(commands, "Received by a recipient", true),
	)

	rows[1].source_message_id_hex = nil
	rows[1].invalidation_status = "local_publish_failed"
	timeline_apply(nil, &ui, &page)
	testing.expect(
		t,
		shows(layout(&ui), "Relay publication failed", true),
		"a failed publish is shown as a failure",
	)
	rows[1].invalidation_status = nil
	rows[1].recipient_confirmed = true
	timeline_apply(nil, &ui, &page)
	testing.expect(
		t,
		shows(layout(&ui), "Received by a recipient", true),
		"peer confirmation does not require a relay ID",
	)
	rows[1].recipient_confirmed = false
	rows[1].invalidation_status = "LosingBranch"
	timeline_apply(nil, &ui, &page)
	commands = layout(&ui)
	testing.expect(
		t,
		shows(commands, "Unknown", true) && !shows(commands, "Relay delivery pending", true),
	)

	rows[1].group_id_hex = "other-group"
	timeline_apply(nil, &ui, &page)
	commands = layout(&ui)
	testing.expect(
		t,
		shows(commands, "This message is no longer available.", true),
		"another group's matching ID cannot replace the target",
	)
	testing.expect(
		t,
		!shows(commands, edited, true),
		"an evicted message leaves no stale edit time",
	)

	ui.selected = -1
	timeline_drain(&ui, nil)
	testing.expect(
		t,
		!modal_open(&ui),
		"a leave result closes details even when the timeline rows remain",
	)
}
