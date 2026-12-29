package main

import "base:runtime"
import "core:testing"
import "core:strings"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
import_setup_decisions :: proc(t: ^testing.T) {
	A :: marmot.Onboarding_Action
	actions := [?]A{.Retry, .Continue_Without}
	steps := [?]marmot.Onboarding_State {
		{step = .Profile, status = .Needs_Input, actions = raw_data(actions[:]), actions_len = 2},
		{step = .Follows, status = .Skipped},
		{step = .Relays, status = .Needs_Input, actions = raw_data(actions[:]), actions_len = 2},
		{step = .Inbox_Relays, status = .Passed},
		{step = .Single_Device, status = .Needs_Input, actions = raw_data(actions[:]), actions_len = 2},
	}
	s := marmot.Onboarding_Snapshot{revision = 9, steps = raw_data(steps[:]), steps_len = len(steps)}
	testing.expect_value(t, import_choice(&s).command, Import_Command.Skip)
	steps[0].status = .Skipped
	testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
	testing.expect(t, import_choice(&s).retry)
	for step in ([]marmot.Onboarding_Step{.Relays, .Inbox_Relays}) {
		steps[2].step = step
		actions[1] = .Use_Recommended_Relays
		testing.expect_value(t, import_choice(&s).command, Import_Command.Preview)
		proposal := marmot.Onboarding_Proposal{step = step, revision = s.revision}
		s.proposal = &proposal
		testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
		actions[1] = .Approve_Repair
		testing.expect_value(t, import_choice(&s).command, Import_Command.Publish)
		proposal.revision -= 1
		testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
		proposal.revision = s.revision
		proposal.step = .Profile
		testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
		s.proposal = nil
	}
	steps[2].status = .Passed
	actions[1] = .Continue_Anyway
	testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
	notice: marmot.Onboarding_Notice
	s.single_device_notice = &notice
	testing.expect_value(t, import_choice(&s).command, Import_Command.Acknowledge)
	notice.has_acknowledged_at = true
	testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
	notice.has_acknowledged_at = false
	s.cancellation_pending = true
	testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
	s.cancellation_pending = false
	steps[4].step = .Key_Package
	steps[4].status = .Retryable_Failure
	testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
	testing.expect(t, import_choice(&s).retry)
	s.ready = true
	testing.expect_value(t, import_choice(&s).command, Import_Command.Blocked)
}

@(test)
import_setup_cards :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Import setup")
	defer rl.CloseWindow()
	rl.SetClipboardText("  synthetic  ")
	rl.ClearMatchingClipboard("unrelated")
	testing.expect(t, string(rl.GetClipboardText()) == "  synthetic  ")
	input: Ui_State
	append(&input.login_input, ..transmute([]u8)string("synthetic"))
	forget_import_input(&input)
	testing.expect(t, cap(input.login_input) == 0)
	testing.expect(t, string(rl.GetClipboardText()) == "")
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	set_locale("en")
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}
	ui := Ui_State{selected = -1, row_menu = -1, member_menu = -1, login_method = .Import}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	action := [?]marmot.Onboarding_Action{.Continue_Anyway}
	step := [?]marmot.Onboarding_State {
		{step = .Single_Device, status = .Needs_Input, actions = raw_data(action[:]), actions_len = 1},
	}
	notice := marmot.Onboarding_Notice{discovery_complete = true}
	s := marmot.Onboarding_Snapshot{
		account_id_hex = "synthetic", steps = raw_data(step[:]), steps_len = 1,
		single_device_notice = &notice,
	}
	job := Auth_Job{method = .Import, setup = &s, setup_waiting = true}
	auth_job = &job
	defer {g_ui, g_prefs, auth_job = nil, nil, nil}
	check :: proc(t: ^testing.T, ui: ^Ui_State, expected, button: string) {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		nendo.update_scroll(.Off, {}, 1.0 / 60)
		found, label := false, false
		for cmd in build_layout(ui, 0) {
			if cmd.kind != .Text {continue}
			found ||= strings.contains(cmd.text.text, expected)
			label ||= cmd.text.text == button
		}
		testing.expect(t, found && label, expected)
		testing.expect(t, nendo.element(nendo.id("LoginCancel")).found)
	}
	for width in ([]i32{1024, 390}) {
		rl.SetWindowSize(width, 700)
		nendo.set_dimensions({f32(width), 700})
		step[0].step, action[0], s.proposal = .Single_Device, .Continue_Anyway, nil
		notice.discovery = .None_Found
		check(t, &ui, "No other", "Continue")
		notice.discovery = .Other_Installation_Possible
		check(t, &ui, "already", "Continue anyway")
		notice.discovery = .Unknown
		check(t, &ui, "ruled out", "Continue anyway")
		check(t, &ui, "key package", "Continue anyway")
		step[0].step, action[0] = .Inbox_Relays, .Use_Recommended_Relays
		check(t, &ui, "No working", "Review default relays")
		action[0] = .Approve_Repair
		urls := [?]cstring{"wss://relay.example"}
		proposal := marmot.Onboarding_Proposal{
			step = .Inbox_Relays, read_relays = raw_data(urls[:]), read_relays_len = 1,
		}
		s.proposal = &proposal
		check(t, &ui, "wss://relay.example", "Publish relay list")
		job.err = "Synthetic failure"
		check(t, &ui, job.err, "Publish relay list")
		job.err = ""
	}
}

@(test)
import_cancel_inventory :: proc(t: ^testing.T) {
	cancel :: proc "c" (client: ^marmot.Client, id: cstring) -> marmot.Status {
		list := cast(^marmot.Account_Summary_List)client
		list.items[0].signed_out = true
		return .OK
	}
	remove :: proc "c" (client: ^marmot.Client, id: cstring) -> marmot.Status {
		list := cast(^marmot.Account_Summary_List)client
		if list.items[0].signed_out && list.items[0].account_id_hex == id {list.len = 0}
		return .OK
	}
	s := marmot.Onboarding_Snapshot{account_id_hex = "synthetic"}
	row := marmot.Account_Summary{account_id_hex = s.account_id_hex, local_signing = true}
	list := marmot.Account_Summary_List{items = &row, len = 1}
	job := Auth_Job{client = cast(^marmot.Client)&list, setup = &s, hex = "synthetic"}
	ui: Ui_State
	for resumed in ([]bool{false, true}) {
		list.len, row.signed_out = resumed ? 1 : 0, false
		import_prior_state(&job, &list, []Account_Setup{.Pending})
		testing.expect_value(t, job.first_import, !resumed)
		list.len = 1
		accounts_adopt(&ui, job.client, &list, []Account_Setup{.Pending})
		testing.expect(t, len(ui.accounts) == 0)
		import_cancel(&job, cancel, remove)
		testing.expect(t, row.signed_out && list.len == 0)
		accounts_adopt(&ui, job.client, &list)
		testing.expect(t, len(ui.accounts) == 0 && len(ui.signed_out_accounts) == 0)
	}
	for state in ([]Account_Setup{.Complete, .Unknown}) {
		list.len, row.signed_out = 1, false
		import_prior_state(&job, &list, []Account_Setup{state})
		import_cancel(&job, cancel, remove)
		testing.expect(t, row.signed_out && list.len == 1)
	}
}

@(test)
import_transient_failure :: proc(t: ^testing.T) {
	step := marmot.Onboarding_State{step = .Relays, status = .Pending}
	s := marmot.Onboarding_Snapshot{steps = &step, steps_len = 1}
	job := Auth_Job{setup = &s, err = "synthetic failure"}
	testing.expect(t, import_should_cancel(&job))
	action := marmot.Onboarding_Action.Retry
	step.status, step.actions, step.actions_len = .Retryable_Failure, &action, 1
	testing.expect(t, !import_should_cancel(&job))
	for command in ([]Import_Command{.Skip, .Preview, .Publish, .Acknowledge, .Retry}) {
		job.setup_command = command
		testing.expect(t, !import_should_cancel(&job))
		job.cancelled = true
		testing.expect(t, import_should_cancel(&job))
		job.cancelled = false
	}
}
