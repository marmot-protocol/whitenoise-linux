package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:time"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
message_pin_scope :: proc(t: ^testing.T) {
	ui := Ui_State{account_ref = "first", messages_account = "first", messages_group = "camp"}
	append(&ui.chats, Chat_Row_Ui{group_id = "camp"}, Chat_Row_Ui{group_id = "lake"})
	append(&ui.messages, Msg_Ui{id = "one", group = "camp", sender_id = "ash", body = "Private directions"})
	defer {
		delete(ui.messages); delete(ui.chats); delete(ui.blocked)
		message_unpin(&ui, "first:camp")
		delete(ui.prefs.message_pins)
	}
	msg := &ui.messages[0]
	message_pin_toggle(&ui, msg^)
	pin := ui.prefs.message_pins["first:camp"]
	testing.expect(t, ui.settings_dirty && pin.group == "camp" && pin.id == "one")
	data, err := json.marshal(ui.prefs, allocator = context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	testing.expect(t, !strings.contains(string(data), msg.body))
	restored: Prefs
	if !testing.expect(t, json.unmarshal(data, &restored, allocator = context.temp_allocator) == nil) {return}
	testing.expect(t, restored.message_pins["first:camp"] == pin)
	msg.body = "Edited directions"
	label, ok := message_pin_preview(&ui, pin)
	testing.expect(t, ok && label == msg.body)
	ui.blocked["ash"] = true
	label, ok = message_pin_preview(&ui, pin)
	testing.expect(t, !ok && label != msg.body && message_pin_key(&ui, msg^) == "")
	ui.blocked["ash"] = false
	msg.deleted = true
	label, ok = message_pin_preview(&ui, pin)
	testing.expect(t, !ok && label != msg.body && message_pin_key(&ui, msg^) == "")
	msg.deleted = false
	ui.selected = 1
	testing.expect(t, message_pin_key(&ui, msg^) == "")
	ui.selected, ui.account_ref = 0, "second"
	testing.expect(t, message_pin_key(&ui, msg^) not_in ui.prefs.message_pins)
	ui.account_ref = "first"
	ui.exhausted_pin = pin
	msg.id = "two"
	message_pin_toggle(&ui, msg^)
	testing.expect(t, ui.exhausted_pin == {})
	testing.expect_value(t, ui.prefs.message_pins["first:camp"].id, "two")
	message_pin_toggle(&ui, msg^)
	testing.expect_value(t, len(ui.prefs.message_pins), 0)
}

@(test)
message_pin_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Visual) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Pinned message")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	load_themes(); apply_theme(0, 0); init_fonts(); set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer delete(memory)
	ui := Ui_State{
		account_ref = "fixture", messages_account = strings.clone("fixture"), messages_group = strings.clone("camp"),
		page = .Chats, prefs = default_prefs(), row_menu = -1, member_menu = -1, selected_contact = -1,
	}
	ui.prefs.reduce_motion = true
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	append(&ui.chats, Chat_Row_Ui{group_id = "camp", title = "Walking club"})
	for i in 0 ..< 30 {
		text := i == 7 ? "Meet at the north gate at nine." : fmt.tprintf("Route update %d", i + 1)
		append(&ui.messages, Msg_Ui{
			group = "camp", id = fmt.tprintf("event-%d", i), sender = "Ash", body = text,
			blocks = parse_md_text(text), at = "08:30",
		})
	}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		forced_release = false
		menu_press = {}
		wrap_clear()
	}
	point :: proc(id: nendo.Id) {
		box := nendo.element(id).rect
		nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
	}
	open_msg_menu(&ui, "event-7", .Pointer, "camp")
	for _ in 0 ..< 4 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
	menu_press = nendo.id("CtxPin")
	if !testing.expect(t, nendo.element(menu_press).found) {return}
	point(menu_press)
	forced_release = true
	handle_ctx_menu(&ui, nil)
	forced_release = false
	if !testing.expect_value(t, ui.prefs.message_pins["fixture:camp"].id, "event-7") {return}
	client: marmot.Client
	for width in ([]i32{1024, 360}) {
		rl.SetWindowSize(width, 700)
		nendo.set_dimensions({f32(width), 700})
		for _ in 0 ..< 4 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
		view := nendo.element(nendo.id("Timeline")).rect
		bar := nendo.element(nendo.id("PinBar"))
		if !testing.expect(t, bar.found && bar.rect.y + bar.rect.height <= view.y) {return}
		scroll := nendo.scroll(nendo.id("Timeline"))
		scroll.position.y = scroll.viewport.height - scroll.content.height
		for _ in 0 ..< 3 {build_layout(&ui, 0)}
		testing.expect_value(t, nendo.element(nendo.id("PinBar")).rect.y, bar.rect.y)
		testing.expect(t, nendo.element(nendo.id("PinRemove")).rect.x < f32(width))
		point(nendo.id("PinJump"))
		forced_release = true
		handle_chat(&ui, &client)
		forced_release = false
		if !testing.expect(t, ui.jump_id == "event-7" && ui.jump_group == "camp") {return}
		for _ in 0 ..< 6 {build_layout(&ui, 0); timeline_scroll_apply(&ui)}
		row := nendo.element(nendo.id("MsgRow", 7))
		testing.expect(t, row.found && row.rect.y >= view.y && row.rect.y + row.rect.height <= view.y + view.height)
		rl.BeginDrawing()
		draw_frame(build_layout(&ui, 0))
		rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-message-pin-%d.png", width))
		rl.EndDrawing()
	}
	ui.messages[7].id = "another-page"
	ui.tl_has_more = true
	job: Timeline_Work
	previous := timeline_job
	timeline_job = &job
	defer {timeline_job = previous}
	point(nendo.id("PinJump"))
	forced_release = true
	testing.expect(t, handle_message_pin(&ui, &client) && gs_seek_jump(&ui))
	testing.expect(t, job.request == .Older && ui.jump_id == "event-7")
	ui.timeline_paging = false
	ui.tl_has_more, ui.tl_has_after = false, true
	testing.expect(t, !gs_seek_jump(&ui))
	jump_clear(&ui)
	pin := ui.prefs.message_pins["fixture:camp"]
	label, available := message_pin_preview(&ui, pin)
	testing.expect(t, !available && label == tr("Message unavailable"))
	handle_chat(&ui, &client)
	testing.expect(t, ui.jump_id == "" && !ui.gs_jump_pending && !ui.timeline_loading)

	rows := [?]marmot.Timeline_Message_Record {
		{kind = 9, message_id_hex = "new", plaintext = "New route", timeline_at = 31},
	}
	page := marmot.Timeline_Page {
		messages = raw_data(rows[:]), messages_len = len(rows), has_more_before = true,
	}
	timeline_apply(nil, &ui, &page, live_at = time.tick_now())
	_, available = message_pin_preview(&ui, pin)
	testing.expect(t, available && ui.exhausted_pin == {})
	testing.expect(t, handle_message_pin(&ui, &client) && ui.gs_jump_pending)
	append(&ui.messages, Msg_Ui{id = "event-7", group = "camp", thread_of = "event-1"})
	testing.expect(t, gs_seek_jump(&ui) && thread_cur(&ui) == "event-1")
	testing.expect(t, !gs_seek_jump(&ui) && ui.gs_flash_id == "event-7")
	point(nendo.id("PinRemove"))
	testing.expect(t, handle_message_pin(&ui, &client))
	testing.expect_value(t, len(ui.prefs.message_pins), 0)
}
