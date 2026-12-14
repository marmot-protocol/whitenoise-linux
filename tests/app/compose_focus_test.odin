package main

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:text/edit"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// Up in an empty composer edits the newest own message the current view
// shows, skipping agent items, other senders, tombstones and other threads.
@(test)
compose_up_edits_latest_own :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer {
		nendo.set_context(previous)
		delete(memory)
	}

	ui := Ui_State {
		account_ref = "account",
		selected    = 0,
		row_menu    = -1,
		focus       = .Compose,
	}
	defer {
		clear_edit_target(&ui)
		delete(ui.accounts)
		delete(ui.chats)
		delete(ui.drafts)
		delete(ui.messages)
		delete(ui.compose)
		delete(ui.thread_stack)
	}
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "g"})
	append(
		&ui.messages,
		Msg_Ui{id = "a", body = "older", mine = true},
		Msg_Ui{id = "b", body = "latest", mine = true},
		Msg_Ui{id = "agent", body = "checking", mine = true, kind = KIND_AGENT_ITEM},
		Msg_Ui{id = "c", body = "theirs"},
		Msg_Ui{id = "d", mine = true, deleted = true},
		Msg_Ui{id = "e", body = "in thread", mine = true, thread_of = "b"},
	)
	client: marmot.Client
	press_up :: proc(ui: ^Ui_State, client: ^marmot.Client) {
		rl.PushKey(.UP, true)
		handle_chat(ui, client)
		rl.PushKey(.UP, false)
	}

	// A draft in the composer keeps Up as a caret key.
	append(&ui.compose, 'x')
	press_up(&ui, &client)
	testing.expect_value(t, ui.editing, "")

	clear(&ui.compose)
	press_up(&ui, &client)
	testing.expect_value(t, ui.editing, "b")
	testing.expect_value(t, string(ui.compose[:]), "latest")

	// Inside thread b, the only own row is e.
	clear_edit_target(&ui)
	clear(&ui.compose)
	append(&ui.thread_stack, Thread_Root{id = "b"})
	press_up(&ui, &client)
	testing.expect_value(t, ui.editing, "e")
	testing.expect_value(t, string(ui.compose[:]), "in thread")

	clear_edit_target(&ui)
	clear(&ui.compose)
	clear(&ui.thread_stack)
	ui.notes_primary = "g"
	append(&ui.notes_groups, "g", "older-notes")
	append(&ui.notes_reinitialized, "older-notes")
	defer {delete(ui.notes_groups); delete(ui.notes_reinitialized)}
	append(
		&ui.messages,
		Msg_Ui{id = "closed", group = "older-notes", body = "Read only", mine = true},
	)
	press_up(&ui, &client)
	testing.expect_value(t, ui.editing, "b")
	testing.expect_value(t, string(ui.compose[:]), "latest")
}

@(test)
reinitialized_notes_cancels_only_affected_controls :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	ui := Ui_State {
		notes_primary = "notes",
		picker_open   = true,
		picker_mode   = .Group_Image,
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "notes"})
	append(&ui.notes_groups, "notes", "older-notes")
	ed_set(&ui, &ui.compose, "draft")
	defer {
		clear_reply(&ui)
		delete(
			ui.chats,
		); delete(ui.notes_groups); delete(ui.notes_reinitialized); delete(ui.compose)
	}
	ui.replying = strings.clone("old")
	ui.replying_group = strings.clone("older-notes")
	append(&ui.notes_reinitialized, "older-notes")
	close_reinitialized_composer(&ui)
	testing.expect_value(t, ui.replying, "")
	testing.expect_value(t, composer_message_group(&ui), "notes")
	testing.expect_value(t, string(ui.compose[:]), "draft")
	testing.expect(t, ui.picker_open && ui.picker_mode == .Group_Image)

	ui.picker_mode = .Message
	ui.picker_target, ui.picker_target_group = "current", "notes"
	close_reinitialized_composer(&ui)
	testing.expect(t, ui.picker_open)
	ui.picker_target, ui.picker_target_group = "old", "older-notes"
	close_reinitialized_composer(&ui)
	testing.expect(t, !ui.picker_open)
}

@(test)
reinitialized_reply_discards_stale_send_actions :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	previous := nendo.current_context()
	previous_confirm := confirm_shown
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer {
		nendo.set_context(previous)
		delete(memory)
		confirm_shown = previous_confirm
		forced_release = false
	}
	ui := Ui_State {
		notes_primary = "notes",
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "notes"})
	append(&ui.notes_groups, "notes", "old")
	ui.replying, ui.replying_group = strings.clone("message"), strings.clone("old")
	ed_set(&ui, &ui.compose, "draft")
	defer {
		clear_reply(&ui)
		delete(
			ui.chats,
		); delete(ui.notes_groups); delete(ui.notes_reinitialized); delete(ui.compose)
		delete(ui.confirm.arg); delete(ui.confirm.name); delete(ui.confirm.account)
		confirm_close(&ui)
	}
	nendo.begin()
	if nendo.box(nendo.id("ComposeTools"))({width = nendo.fixed(40), height = nendo.fixed(40)}) {
		if nendo.box(nendo.id("SendBtn"))({width = nendo.fixed(32), height = nendo.fixed(32)}) {}
	}
	nendo.end(0)
	nendo.set_pointer({8, 8}, .Down)
	composer_capture_press(&ui)
	forced_release = true
	testing.expect(t, composer_clicked("SendBtn"))
	confirm_ask(&ui, .Say_GM, "notes")
	append(&ui.notes_reinitialized, "old")
	close_reinitialized_composer(&ui)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	testing.expect(t, !composer_clicked("SendBtn"))
	composer_capture_press(&ui)
	testing.expect(t, !composer_clicked("SendBtn"))
	testing.expect_value(t, string(ui.compose[:]), "draft")
}

// Reply and Edit from the context menu hand the keyboard to the composer.
@(test)
ctx_reply_edit_focus :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	rl.InitWindow(800, 600, "Message action focus")
	defer rl.CloseWindow()
	old_zoom := UI_ZOOM
	UI_ZOOM = 1
	defer {UI_ZOOM = old_zoom}
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer {
		nendo.set_context(previous)
		delete(memory)
		forced_release = false
	}

	ui := Ui_State {
		row_menu = -1,
	}
	defer {
		close_msg_menu(&ui)
		delete(ui.ctx_items)
		delete(ui.chats)
		delete(ui.messages)
		delete(ui.compose)
		clear_reply(&ui)
		clear_edit_target(&ui)
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "test"})
	append(&ui.messages, Msg_Ui{id = "m", sender = "you", body = "hello", mine = true})
	client: marmot.Client

	for item in ([]string{"CtxReply", "CtxEdit"}) {
		ui.focus = .Search
		open_msg_menu(&ui, "m", .Pointer)
		ui.ctx_x, ui.ctx_y = 24, 24
		nendo.begin()
		context_menu(&ui, ui.messages[0])
		nendo.end(0)
		box := nendo.element(nendo.id(item)).rect
		nendo.set_pointer({box.x + 4, box.y + 4}, .Up)
		// A menu row acts only when the press also landed on it.
		menu_press = {}
		forced_press = true
		nendo.begin()
		context_menu(&ui, ui.messages[0])
		nendo.end(0)
		forced_press = false
		forced_release = true
		handle_ctx_menu(&ui, &client)
		forced_release = false
		testing.expect_value(t, ui.focus, Focus.Compose)
	}
	testing.expect_value(t, ui.replying, "m")
	testing.expect_value(t, ui.editing, "m")
	testing.expect_value(t, string(ui.compose[:]), "hello")

	append(&ui.thread_stack, Thread_Root{id = "m"})
	defer delete(ui.thread_stack)
	open_msg_menu(&ui, "m", .Pointer)
	nendo.begin()
	context_menu(&ui, ui.messages[0])
	nendo.end(0)
	testing.expect(t, nendo.element(nendo.id("CtxCopy")).found)
	testing.expect(t, !nendo.element(nendo.id("CtxThread")).found)
}

// Escape leaves the chat open until its controls and unsent draft are clear.
@(test)
escape_keeps_draft :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer {
		nendo.set_context(previous)
		delete(memory)
	}

	ui := Ui_State {
		account_ref = "account",
		selected    = 0,
		row_menu    = -1,
		focus       = .Filter,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer {
		edit.destroy(&ui.ed)
		text_field_live = false
		clear_edit_target(&ui)
		jump_clear(&ui)
		delete(ui.gs_flash_id)
		delete(ui.gs_flash_group)
		for root in ui.thread_stack {delete(root.id)}
		delete(ui.thread_stack)
		delete(ui.staged)
		delete(ui.accounts)
		delete(ui.chats)
		delete(ui.compose)
		delete(ui.sidebar_filter)
	}
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "g"})
	client: marmot.Client
	press_escape :: proc(ui: ^Ui_State, client: ^marmot.Client) {
		rl.PushKey(.ESCAPE, true)
		defer rl.PushKey(.ESCAPE, false)
		if !handle_shell_back(ui, false, false) {handle_chat(ui, client)}
	}

	press_escape(&ui, &client)
	testing.expect_value(t, ui.focus, Focus.Compose)
	testing.expect_value(t, ui.selected, 0)

	for typed in ([2]rune{' ', 'あ'}) {
		{
			context.allocator = runtime.default_context().allocator
			rl.PushChar(typed)
		}
		press_escape(&ui, &client)
		testing.expect_value(t, ui.selected, 0)
		testing.expect_value(t, string(ui.compose[:]), typed == ' ' ? " " : "あ")
		clear(&ui.compose)
	}

	ui.timeline_focus.id = nendo.id("Timeline")
	press_escape(&ui, &client)
	testing.expect_value(t, ui.timeline_focus.id.id, u32(0))
	testing.expect_value(t, ui.selected, 0)

	ui.group_files_open = true
	ui.group_files_menu = .Type
	press_escape(&ui, &client)
	testing.expect(t, ui.group_files_open && ui.group_files_menu == .None)
	press_escape(&ui, &client)
	testing.expect(t, !ui.group_files_open)
	testing.expect_value(t, ui.selected, 0)

	append(&ui.thread_stack, Thread_Root{id = strings.clone("thread")})
	set_edit_target(&ui, Msg_Ui{id = "m", group = "g"})
	press_escape(&ui, &client)
	testing.expect_value(t, ui.editing, "")
	testing.expect_value(t, thread_cur(&ui), "thread")

	ui.replying = strings.clone("m")
	press_escape(&ui, &client)
	testing.expect_value(t, ui.replying, "")
	testing.expect_value(t, thread_cur(&ui), "thread")

	append(&ui.compose, "draft")
	press_escape(&ui, &client)
	testing.expect_value(t, thread_cur(&ui), "")
	press_escape(&ui, &client)
	testing.expect_value(t, string(ui.compose[:]), "draft")
	testing.expect_value(t, ui.selected, 0)

	clear(&ui.compose)
	append(&ui.staged, Staged_File{name = "attachment.txt"})
	press_escape(&ui, &client)
	testing.expect_value(t, ui.selected, 0)
	testing.expect_value(t, len(ui.staged), 1)
}

@(test)
escape_during_chat_job :: proc(t: ^testing.T) {
	if !test_isolated("escape_during_chat_job") {return}
	context.allocator = runtime.default_context().allocator
	memory: []u8
	init_layout(&memory, 32768, {1000, 700})
	defer delete(memory)

	ui := Ui_State {
		account_ref   = "account",
		selected      = -1,
		row_menu      = -1,
		member_menu   = -1,
		new_chat_open = true,
		nc_page       = .Group,
		focus         = .NC_Name,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer {
		edit.destroy(&ui.ed)
		chats_collect()
		for row in ui.chats {chat_free(row)}
		delete(ui.chats)
		delete(ui.compose)
		delete(ui.prefs.last_chat)
		account_jobs_stop()
	}
	append(&ui.chats, chat_clone(Chat_Row_Ui{group_id = "g"}))
	queue_completed_job :: proc(job: ^Account_Job, ui: ^Ui_State) {
		job.account = strings.clone(ui.account_ref)
		job.worker = thread.create_and_start(proc() {})
		thread.join(job.worker)
		append(&account_jobs, job)
	}
	create := new(Account_Job)
	create.kind, create.form, create.open_chat = .Create_Chat, .Group, true
	create.result = strings.clone("g")
	queue_completed_job(create, &ui)

	rl.PushKey(.ESCAPE, true)
	defer rl.PushKey(.ESCAPE, false)
	keys_captured := shell_back_keys_open(&ui)
	account_job_drain(&ui)
	testing.expect(t, !ui.new_chat_open)
	testing.expect_value(t, ui.selected, 0)
	testing.expect(t, !handle_shell_back(&ui, false, keys_captured))
	testing.expect_value(t, ui.selected, 0)

	ui.row_menu = 0
	keys_captured = shell_back_keys_open(&ui)
	rows := [?]marmot.Presented_Chat_Row {
		{row = {group_id_hex = "other"}},
		{row = {group_id_hex = "g"}},
	}
	list := marmot.Presented_Chat_List {
		rows     = raw_data(rows[:]),
		rows_len = len(rows),
	}
	refresh := Chat_List_Work {
		account        = "account",
		rows           = &list,
		notes_complete = true,
	}
	chat_list_apply(&ui, &refresh)
	testing.expect_value(t, ui.row_menu, -1)
	testing.expect_value(t, ui.selected, 1)
	testing.expect(t, !handle_shell_back(&ui, false, keys_captured))
	testing.expect_value(t, ui.selected, 1)

	rl.PushKey(.ESCAPE, false)
	ui.show_members, ui.info_tab = true, .Settings
	ov_show(&ui)
	avatar := new(Account_Job)
	avatar.kind = .Avatar
	avatar.group = strings.clone("g")
	queue_completed_job(avatar, &ui)
	rl.PushKey(.ESCAPE, true)
	handle_openverse(&ui, nil)
	rl.PushKey(.ESCAPE, false)
	close_group_info(&ui)
	account_job_drain(&ui)
	testing.expect_value(t, ui.focus, Focus.Compose)
	rl.PushKey(.ESCAPE, true)
	testing.expect(t, handle_shell_back(&ui, false, false))
	testing.expect_value(t, ui.selected, -1)
}
