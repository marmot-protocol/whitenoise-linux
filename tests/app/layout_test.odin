package main

import "base:runtime"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"

import marmot "../marmot"
import "nendo"

@(private)
nendo_test_mutex: sync.Mutex

@(test)
reinitialized_pending_retry_is_discardable :: proc(t: ^testing.T) {
	context.allocator = runtime.default_context().allocator
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	previous := nendo.current_context()
	previous_ui := g_ui
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer {g_ui = previous_ui; nendo.set_context(previous); delete(memory)}

	ui := Ui_State {
		account_ref = "account",
	}
	g_ui = &ui
	append(&ui.accounts, Account_Row_Ui{id_hex = ui.account_ref})
	append(&ui.chats, Chat_Row_Ui{group_id = "selected"})
	append(&ui.archived, Chat_Row_Ui{group_id = "older", archived = true})
	append(&ui.notes_reinitialized, "notes-source")
	append(
		&ui.pending,
		Pending_Send {
			account_ref = strings.clone(ui.account_ref),
			group_id = strings.clone("older"),
			body = strings.clone("unsent caption"),
			ticket = 5,
			failed = true,
		},
	)
	defer {
		for &p in ui.pending {free_pending(&p)}
		delete(ui.pending); delete(ui.accounts); delete(ui.chats)
		delete(ui.archived); delete(ui.notes_reinitialized)
	}
	append(
		&ui.pending[0].atts,
		Pending_Att{name = strings.clone("file.txt"), data = slice.clone([]u8{1, 2})},
	)
	retry := pending_retry_id(ui.pending[0].ticket)
	nendo.begin()
	pending_row(0, &ui, ui.pending[0])
	nendo.end(0)
	testing.expect(t, nendo.element(retry).found)

	ui.archived[0].reinitialized = true
	for queued in ([]bool{true, false}) {
		ui.pending[0].failed, ui.pending[0].queued = !queued, queued
		testing.expect_value(t, chat_send_state("older"), Send_State.Failed)
		nendo.begin()
		pending_row(0, &ui, ui.pending[0])
		commands := nendo.end(0)
		testing.expect(t, !nendo.element(retry).found)
		testing.expect(t, nendo.element(nendo.id("PendingDelete", 0)).found)
		read_only, body := false, false
		for command in commands {
			if command.kind != .Text {continue}
			text := command.text.text
			read_only ||= text == tr("Chat is read-only")
			body ||= text == "unsent caption"
			testing.expect(t, text != tr("Will retry automatically"))
		}
		testing.expect(t, read_only && body)
	}
	testing.expect_value(t, ui.pending[0].atts[0].data[1], u8(2))
	discard_pending(&ui, 0)
	testing.expect_value(t, len(ui.pending), 0)

	notes := Pending_Send {
		account_ref = ui.account_ref,
		group_id    = "notes-source",
	}
	testing.expect(t, !pending_send_allowed(&ui, notes))
	append(&ui.accounts, Account_Row_Ui{id_hex = "other-account"})
	notes.account_ref = "other-account"
	testing.expect(t, pending_send_allowed(&ui, notes))
}

@(test)
pending_delete_clicks :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	previous_home := data_home
	data_home = "/tmp/wn-pending-click-test"
	defer {data_home = previous_home}

	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {800, 600})
	defer {
		nendo.set_context(previous)
		delete(memory)
	}
	ui := Ui_State {
		selected    = 0,
		row_menu    = -1,
		account_ref = "account",
	}
	append(&ui.accounts, Account_Row_Ui{id_hex = "account", name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "group"})
	defer delete(ui.chats)
	defer delete(ui.accounts)
	defer delete(ui.pending)
	client: marmot.Client
	forced_release = true
	defer forced_release = false
	buttons := []string{"PendingDelete", "PendingDeleteEnd"}
	started := time.tick_now()
	fresh := Pending_Send {
		sending_since = started,
	}
	testing.expect(t, pending_can_delete(Pending_Send{failed = true}, started))
	testing.expect(t, pending_can_delete(Pending_Send{queued = true}, started))
	testing.expect(
		t,
		!pending_can_delete(fresh, time.tick_add(started, PENDING_DELETE_DELAY - time.Nanosecond)),
	)
	testing.expect(t, pending_can_delete(fresh, time.tick_add(started, PENDING_DELETE_DELAY)))
	nendo.begin()
	pending_row(0, &ui, fresh)
	nendo.end(0)
	for button in buttons {
		testing.expect(t, !nendo.element(nendo.id(button, 0)).found)
	}
	for button in buttons {
		for state in 0 ..< 3 {
			append(
				&ui.pending,
				Pending_Send {
					ticket = 1,
					account_ref = strings.clone("account"),
					group_id = strings.clone("group"),
					body = strings.clone("stuck"),
					failed = state == 0,
					queued = state == 1,
					sending_since = time.tick_add(started, -PENDING_DELETE_DELAY),
				},
			)
			nendo.begin()
			pending_row(0, &ui, ui.pending[0])
			nendo.end(0)
			data := nendo.element(nendo.id(button, 0))
			testing.expect(t, data.found)
			nendo.set_pointer({data.rect.x + 1, data.rect.y + 1}, .Up)
			handle_chat(&ui, &client)
			if state == 2 {
				testing.expect(t, ui.pending[0].dismissed)
				nendo.begin()
				pending_row(0, &ui, ui.pending[0])
				nendo.end(0)
				testing.expect(t, !nendo.element(nendo.id("PendingRow", 0)).found)
				append(
					&sends_done,
					Send_Done{ticket = 1, status = .PUBLISH, err = strings.clone("too large")},
				)
				drain_sends(&ui, nil)
			}
			testing.expect_value(t, len(ui.pending), 0)
		}
	}
}

@(test)
layout_arena_grows :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)

	previous := nendo.current_context()
	previous_overflow := layout_overflow
	memory: []u8
	defer {
		nendo.set_context(nil)
		nendo.set_max_element_count(32768)
		nendo.set_context(previous)
		layout_overflow = previous_overflow
		delete(memory)
	}
	ui: Ui_State
	body := strings.repeat("x\n", 32769)
	defer delete(body)
	p := Pending_Send {
		body   = body,
		failed = true,
	}

	init_layout(&memory, 32768, {800, 600})
	nendo.begin()
	body_text(0, body, BODY_FS, TEXT)
	nendo.end(0)
	testing.expect(t, layout_overflow)

	init_layout(&memory, nendo.max_element_count() * 2, {800, 600})
	nendo.begin()
	body_text(0, body, BODY_FS, TEXT)
	pending_row(0, &ui, p)
	nendo.end(0)
	testing.expect(t, !layout_overflow)
	testing.expect(t, nendo.element(nendo.id("PendingDelete", 0)).found)
}
