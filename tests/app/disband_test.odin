package main

import marmot "../marmot"
import "base:runtime"
import "core:strings"
import "core:testing"
import "nendo"
import rl "sdlrl"

@(test)
disband_permissions_require_current_admin :: proc(t: ^testing.T) {
	state := marmot.Group_Management_State{can_enable_disbanding = true}
	testing.expect_value(t, disband_option(nil), .None)
	testing.expect_value(t, disband_option(&state), .None)
	state.is_self_admin = true
	testing.expect_value(t, disband_option(&state), .Enable)
	state.has_disbanding_blockers = true
	testing.expect_value(t, disband_option(&state), .Blocked)
	state.has_disbanding_blockers = false
	state.disbanding_enabled = true
	testing.expect_value(t, disband_option(&state), .None)
	state.can_disband = true
	testing.expect_value(t, disband_option(&state), .Disband)
	state.leave_request_pending = true
	testing.expect_value(t, disband_option(&state), .None)
	state.leave_request_pending = false
	state.disbanding = true
	testing.expect_value(t, disband_option(&state), .None)
	state.disbanding = false
	for lifecycle in marmot.Group_Lifecycle_State {
		if lifecycle == .STABLE {continue}
		state.lifecycle_state = lifecycle
		testing.expect_value(t, disband_option(&state), .None)
	}
}

@(test)
disband_confirmation_is_scoped :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	ui := Ui_State {
		account_ref = "self",
		show_members = true,
		group_relays_status = .Ready,
		disband_option = .Enable,
	}
	append(&ui.chats, Chat_Row_Ui{
		group_id = "group", title = "Test group", conversation_kind = .GROUP,
		accepted = true, stable = true,
	})
	append(&ui.members, Member_Ui{is_self = true, is_admin = true}, Member_Ui{})
	defer {
		delete(ui.chats); delete(ui.members)
		delete(ui.confirm.arg); delete(ui.confirm.name)
		delete(ui.confirm.account); delete(ui.confirm.group)
	}
	testing.expect_value(t, conversation_exit_kind(&ui), .Leave_Group)
	confirm_ask(&ui, .Enable_Disbanding, "group", "Test group")
	testing.expect(t, disband_confirmed(&ui, ui.confirm))
	ui.disband_option = .Disband
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	confirm_ask(&ui, .Disband, "group", "Test group")
	title, body, action := confirm_copy(ui.confirm)
	testing.expect(t, strings.contains(title, "everyone") && strings.contains(action, "everyone"))
	testing.expect(t, strings.contains(body, "can't be undone"))
	testing.expect(t, ui.confirm.kind not_in UNDO_KINDS)
	testing.expect(t, disband_confirmed(&ui, ui.confirm))
	ui.account_ref = "other"
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	ui.account_ref = "self"
	ui.chats[0].group_id = "other"
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	ui.chats[0].group_id = "group"
	ui.notes_primary = "group"
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	ui.notes_primary = ""
	ui.chats[0].conversation_kind = .DIRECT
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	ui.chats[0].conversation_kind = .GROUP
	ui.group_relays_status = .Loading
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	ui.group_relays_status = .Ready
	ui.members[0].is_admin = false
	testing.expect(t, !disband_confirmed(&ui, ui.confirm))
	run_confirm(&ui, nil)
	testing.expect_value(t, ui.confirm.kind, .None)
	testing.expect_value(t, len(ui.undo_actions), 0)
}

@(test)
disband_error_survives_chat_switch :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	ui := Ui_State{page = .Chats, account_ref = "self"}
	append(&ui.chats, Chat_Row_Ui{group_id = "other"})
	defer delete(ui.chats)
	for kind in ([]Account_Operation{.Enable_Disbanding, .Disband}) {
		job := Account_Job{kind = kind, account = "self", group = "original", error = "Request failed"}
		disband_complete(&ui, &job)
		testing.expect_value(t, ui.client_status, job.error)
		testing.expect_value(t, ui.client_status_kind, .Error)
		delete(ui.client_status)
		ui.client_status = ""
		job.error = ""
		disband_complete(&ui, &job)
		testing.expect_value(t, ui.client_status, "")
		testing.expect_value(t, ui.chats[0].disband, .None)
	}
}

@(test)
disband_uses_runtime_outcome_and_preserves_history :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1000, 700, "Disband group")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	memory: []u8
	init_layout(&memory, 32768, {1000, 700})
	defer delete(memory)
	ui := Ui_State {
		page = .Chats,
		account_ref = "self",
		row_menu = -1,
		prefs = {reduce_motion = true},
	}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		chats_replace(&ui.chats, {})
		chats_collect()
		delete(ui.messages); delete(ui.compose); delete(ui.members); wrap_clear()
	}
	presented := marmot.Presented_Chat_Row {
		row = {group_id_hex = "group", conversation_kind = .GROUP, self_membership = .MEMBER},
		presentation = {title = {tag = .Literal, body = {literal = "Test group"}}},
	}
	append(&ui.chats, row_to_ui(nil, &presented, ui.account_ref))
	append(&ui.members, Member_Ui{is_self = true, is_admin = true}, Member_Ui{})
	append(&ui.messages, Msg_Ui{id = "earlier", group = "group", body = "Earlier message"})
	append(&ui.compose, "Draft")
	ui.show_members, ui.group_relays_status = true, .Ready
	for option in Disband_Option {
		ui.disband_option = option
		build_layout(&ui, 0)
		testing.expect_value(t, nendo.element(nendo.id("EnableDisbanding")).found, option == .Enable)
		testing.expect_value(t, nendo.element(nendo.id("DisbandGroup")).found, option == .Disband)
		testing.expect(t, nendo.element(nendo.id("LeaveBtn")).found)
	}
	ui.show_members = false
	job := Account_Job{account = "other", group = "group", kind = .Disband}
	disband_complete(&ui, &job)
	testing.expect_value(t, ui.chats[0].disband, .None)
	job.account = "self"
	disband_complete(&ui, &job)
	testing.expect_value(t, ui.chats[0].disband, .Pending)
	testing.expect(t, ui.chat_list_stale && composer_reinitialized(&ui))
	request := marmot.Disband_Request{tag = .Pending}
	presented.row.disband_request = &request
	for outcome in ([]Disband_State{.Pending, .Failed, .None, .Disbanded}) {
		if outcome == .Failed {request.tag = .Failed}
		if outcome == .None {presented.row.disband_request = nil}
		if outcome == .Disbanded {presented.row.lifecycle_state = .DISBANDED}
		ui.chats[0].disband = disband_state(&presented.row)
		testing.expect_value(t, ui.chats[0].disband, outcome)
		pending := Pending_Send{account_ref = "self", group_id = "group"}
		testing.expect_value(t, pending_send_read_only(&ui, pending, permanent_only = true), outcome == .Disbanded)
		testing.expect_value(t, pending_send_read_only(&ui, pending), outcome == .Pending || outcome == .Disbanded)
		build_layout(&ui, 0)
		writable := outcome == .Failed || outcome == .None
		testing.expect_value(t, nendo.element(nendo.id("Composer")).found, writable)
		testing.expect_value(t, nendo.element(nendo.id("DismissDisbandFailure")).found, outcome == .Failed)
		testing.expect(t, nendo.element(nendo.id("MsgRow", 0)).found)
		testing.expect_value(t, string(ui.compose[:]), "Draft")
		if !writable {
			testing.expect_value(t, conversation_exit_kind(&ui), .None)
			queue_send(&ui, nil, "Blocked")
			testing.expect_value(t, len(ui.pending), 0)
		}
	}
}
