package main

import "base:runtime"
import "core:testing"
import "core:thread"
import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
recovery_scope :: proc(t: ^testing.T) {
	ui := Ui_State{page = .Chats, account_ref = "alice"}
	append(&ui.chats, Chat_Row_Ui{group_id = "group"})
	defer delete(ui.chats)
	job := Recovery_Job{account = "alice", group = "group"}
	ui.recovery.job = &job
	testing.expect(t, recovery_current(&ui))
	ui.account_ref = "bob"
	testing.expect(t, !recovery_current(&ui))
	ui.account_ref = "alice"
	ui.chats[0].group_id = "other"
	testing.expect(t, !recovery_current(&ui))
	ui.chats[0].group_id = "group"
	ui.chats[0].pending = true
	testing.expect(t, !recovery_current(&ui))
	ui.chats[0].pending = false
	ui.selected = -1
	testing.expect(t, !recovery_current(&ui))
}

@(test)
recovery_controls :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(360, 640, "Chat recovery")
	defer rl.CloseWindow()
	init_fonts()
	memory: []u8
	init_layout(&memory, 2048, {360, 640})
	defer delete(memory)
	ui := Ui_State{page = .Chats, account_ref = "alice"}
	append(&ui.chats, Chat_Row_Ui{group_id = "group"})
	defer delete(ui.chats)
	client: marmot.Client
	job := Recovery_Job{account = "alice", group = "group", client = &client}
	ui.recovery.job = &job
	draw :: proc(ui: ^Ui_State) {
		nendo.begin()
		recovery_banner(ui)
		nendo.end(0)
	}
	draw(&ui)
	testing.expect(t, !nendo.element(nendo.id("RecoveryBanner")).found)
	job.parked = true
	draw(&ui)
	testing.expect(t, nendo.element(nendo.id("RecoveryRetry")).found)
	testing.expect(t, !nendo.element(nendo.id("RecoveryRejoin")).found)
	author :: "1111111111111111111111111111111111111111111111111111111111111111"
	offers := [2]marmot.Group_Rejoin_Invitation {
		{"first", author, 8, "token-a"},
		{"second", author, 3, "token-b"},
	}
	status := marmot.Group_Recovery_Status {
		group_id_hex = "group",
		rejoin_invitations = raw_data(offers[:]),
		rejoin_invitations_len = 2,
	}
	job.status = &status
	draw(&ui)
	click :: proc(ui: ^Ui_State, id: string, press: bool) -> Recovery_Action {
		rect := nendo.element(nendo.id(id)).rect
		nendo.set_pointer({rect.x + rect.width / 2, rect.y + rect.height / 2}, .Up)
		forced_press, forced_release = press, true
		defer {forced_press, forced_release = false, false}
		return recovery_input(ui, ui.recovery.job.client)
	}
	for id in ([]string{"RecoveryRetry", "RecoveryRejoin", "RecoveryDecline", "RecoveryNext"}) {
		box := nendo.element(nendo.id(id))
		testing.expect(t, box.found && box.rect.x >= 0 && box.rect.x + box.rect.width <= 360)
	}
	testing.expect_value(t, click(&ui, "RecoveryRetry", true), Recovery_Action.Retry)
	testing.expect_value(t, click(&ui, "RecoveryNext", true), Recovery_Action.Read)
	testing.expect_value(t, ui.recovery.index, uint(1))
	draw(&ui)
	testing.expect_value(t, click(&ui, "RecoveryRejoin", true), Recovery_Action.Read)
	testing.expect_value(t, click(&ui, "RecoveryRejoin", false), Recovery_Action.Read)
	testing.expect_value(t, click(&ui, "RecoveryRejoin", true), Recovery_Action.Rejoin)
	testing.expect_value(t, string(job.offer.welcome_id_hex), "second")
	testing.expect_value(t, string(job.offer.local_state_token), "token-b")
	testing.expect_value(t, click(&ui, "RecoveryDecline", true), Recovery_Action.Decline)
	testing.expect_value(t, string(job.offer.welcome_id_hex), "second")
	worker: thread.Thread
	job.worker = &worker
	testing.expect_value(t, click(&ui, "RecoveryDecline", true), Recovery_Action.Read)
	for action in ([]Recovery_Action{.Retry, .Rejoin, .Decline}) {
		job.action = action
		draw(&ui)
		card := nendo.element(nendo.id("RecoveryBanner"))
		bar := nendo.element(nendo.id("RecoveryBusy"))
		testing.expect(t, card.found && bar.found)
		testing.expect_value(t, bar.rect.x, card.rect.x + 10)
		testing.expect(t, bar.rect.y > card.rect.y + 10)
		testing.expect_value(t, bar.rect.y + bar.rect.height + 10, card.rect.y + card.rect.height)
		testing.expect(t, !nendo.element(nendo.id("RecoveryDecline")).found)
	}
	job.worker = nil
	offers[1].local_state_token = nil
	_, ok := recovery_offer(&ui.recovery)
	testing.expect(t, !ok)
}
