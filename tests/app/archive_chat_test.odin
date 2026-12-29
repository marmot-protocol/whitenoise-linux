package main

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:thread"

import "nendo"
import rl "sdlrl"

// SDL and nendo own process globals; run this separately like the other UI tests.
@(test)
archive_chat_dispatch :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	client, _ := temp_test_client(t)
	if client == nil {return}
	rl.InitWindow(1024, 700, "Archive chat")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	locale := g_prefs != nil ? g_prefs.locale : "en"
	set_locale("en")
	defer set_locale(locale)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}
	ui := Ui_State {
		page          = .Chats,
		selected      = 0,
		row_menu      = -1,
		member_menu   = -1,
		audit_scanned = true,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	defer {chats_replace(&ui.chats, {}); chats_collect()}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; forced_release = false; text_field_live = false}

	frame :: proc(ui: ^Ui_State) -> string {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		commands := build_layout(ui, 0)
		text := make([dynamic]u8, context.temp_allocator)
		for command in commands {
			if command.kind != .Text {continue}
			data := command.text.text
			append(&text, data)
			append(&text, ' ')
		}
		return string(text[:])
	}
	point :: proc(t: ^testing.T, name: string) -> bool {
		id := nendo.id(name)
		data := nendo.element(id)
		if !testing.expect(t, data.found, "dispatch target exists") {return false}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		return testing.expect(t, nendo.pointer_over(id), "dispatch target is reachable")
	}

	ui.account_ref = "0000000000000000000000000000000000000000000000000000000000000000"
	append(
		&ui.chats,
		chat_clone({group_id = "selected-chat", title = "Open conversation"}),
		chat_clone({group_id = "menu-chat", title = "Archive example"}),
	)
	ui.row_menu, ui.row_menu_x, ui.row_menu_y = 1, 100, 80
	ui.chats[1].pending = true
	for _ in 0 ..< 3 {frame(&ui)}
	testing.expect(t, !nendo.element(nendo.id("RowDeleteLocal")).found)
	ui.chats[1].pending, ui.chats[1].departed = false, true
	for _ in 0 ..< 3 {frame(&ui)}
	if !point(t, "RowDeleteLocal") {return}
	menu_press = {}
	forced_press = true
	build_layout(&ui, 0)
	forced_press = false
	forced_release = true
	handle_row_menu(&ui, client)
	forced_release = false
	if !testing.expect_value(t, ui.confirm.kind, Confirm_Kind.Delete_Local_Copy) {return}
	testing.expect_value(t, ui.confirm.arg, "menu-chat")
	testing.expect_value(t, ui.confirm.name, "Archive example")
	confirmation := frame(&ui)
	testing.expect(t, strings.contains(confirmation, "chat history"))
	testing.expect(t, strings.contains(confirmation, "won't leave"))
	if !point(t, "ConfirmCancel") {return}
	forced_release = true
	handle_confirm(&ui, client)
	forced_release = false
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	testing.expect_value(t, len(account_jobs), 0)
	testing.expect_value(t, ui.selected, 0)

	ui.chats[1].departed = false
	ui.row_menu = 1
	for _ in 0 ..< 3 {frame(&ui)}
	if !point(t, "RowArchive") {return}
	menu_press = {}
	forced_press = true
	build_layout(&ui, 0)
	forced_press = false
	forced_release = true
	handle_chat(&ui, client)
	forced_release = false
	text := frame(&ui)
	testing.expect(t, strings.contains(text, "Archiving your chat"))
	testing.expect(t, !nendo.element(nendo.id("ConfirmModal")).found)
	testing.expect(t, !nendo.element(nendo.id("ToastUndo")).found)
	for job in account_jobs {thread.join(job.worker)}
	account_job_drain(&ui)
	banner_tick(&ui)
	text = frame(&ui)
	testing.expect(t, strings.contains(text, "Couldn't archive."))
	testing.expect(t, !nendo.element(nendo.id("ToastUndo")).found)
	testing.expect_value(t, ui.selected, 0)
	testing.expect_value(t, len(ui.chats), 2)

	// This synthetic id is unknown to the client. A failed wipe must
	// leave both the menu target and its draft intact.
	key := strings.clone(draft_key(ui.account_ref, "menu-chat"))
	ui.drafts[key] = strings.clone("Keep this")
	defer {draft_delete(&ui, key); delete(ui.drafts)}
	ui.chats[1].reinitialized = true
	ask_delete_local_copy(&ui, ui.chats[1])
	frame(&ui)
	if !point(t, "ConfirmGo") {return}
	forced_release = true
	handle_confirm(&ui, client)
	forced_release = false
	if !testing.expect_value(t, len(account_jobs), 1) {return}
	testing.expect_value(t, account_jobs[0].kind, Account_Operation.Delete_Conversation)
	testing.expect(t, account_jobs[0].local_history_only)
	testing.expect_value(t, account_jobs[0].group, "menu-chat")
	account_job_drain(&ui)
	thread.join(account_jobs[0].worker)
	testing.expect(t, account_jobs[0].error != "")
	account_job_drain(&ui)
	testing.expect_value(t, ui.drafts[key], "Keep this")
	testing.expect_value(t, len(ui.chats), 2)
	testing.expect_value(t, ui.selected, 0)

	rl.SetWindowSize(390, 650)
	if !testing.expect(t, single_pane()) {return}
	ui.chat_folder = "Past chats"
	ui.timeline_loading = true
	append(&ui.archived, Chat_Row_Ui{group_id = "past-chat", archived = true})
	defer {delete(ui.archived); delete(ui.prefs.last_chat); delete(ui.compose)}
	for origin in ([2]Page{.Chats, .Archived}) {
		ui.page = origin
		select_archived_chat(&ui, nil, 0, from_folder = origin == .Chats)
		if !testing.expect(t, ui.page == .Chats && ui.selected >= 0 && phone_detail(&ui)) {return}
		testing.expect_value(t, ui.chats[ui.selected].group_id, "past-chat")
		phone_back_action(&ui)
		testing.expect_value(t, ui.selected, -1)
		testing.expect_value(t, ui.page, origin)
		testing.expect_value(t, ui.chat_folder, "Past chats")
		testing.expect_value(t, phone_detail(&ui), origin == .Archived)
	}
}

@(test)
archive_data_needed_by_folder_editor :: proc(t: ^testing.T) {
	ui := Ui_State {
		page        = .Chats,
		folder_open = true,
		folder_mode = .Move,
	}
	testing.expect(t, !visible_archive_data(&ui))
	ui.folder_mode = .Create
	testing.expect(t, visible_archive_data(&ui))
	ui.folder_open = false
	testing.expect(t, !visible_archive_data(&ui))
}
