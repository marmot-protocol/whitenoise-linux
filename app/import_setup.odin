package main

import "core:mem"
import "core:slice"
import "core:strings"

import marmot "../marmot"
import "nendo"

@(private)
Import_Command :: enum {
	Begin,
	Skip,
	Preview,
	Publish,
	Acknowledge,
	Retry,
	Cancel,
	Blocked,
}

@(private)
Import_Choice :: struct {
	command: Import_Command,
	step:    marmot.Onboarding_Step,
	retry:   bool,
}

// Only offer actions from the first unfinished step. A proposal or a notice
// can remain in the checkpoint after its approval is no longer valid.
@(private)
import_choice :: proc(s: ^marmot.Onboarding_Snapshot) -> Import_Choice {
	choice := Import_Choice{command = .Blocked}
	if s == nil || s.ready || s.cancellation_pending {return choice}
	for state in s.steps[:s.steps_len] {
		if state.status == .Passed || state.status == .Skipped {continue}
		choice.step = state.step
		if state.status != .Needs_Input && state.status != .Retryable_Failure {return choice}
		actions := state.actions[:state.actions_len]
		choice.retry = slice.contains(actions, .Retry)
		switch state.step {
		case .Profile, .Follows:
			if s.proposal == nil && slice.contains(actions, .Continue_Without) {
				choice.command = .Skip
			}
		case .Relays, .Inbox_Relays:
			if p := s.proposal; p != nil {
				if p.step == state.step && p.revision == s.revision &&
				   p.relay_repair == nil && slice.contains(actions, .Approve_Repair) {
					choice.command = .Publish
				}
			} else if slice.contains(actions, .Use_Recommended_Relays) {
				choice.command = .Preview
			}
		case .Single_Device:
			notice := s.single_device_notice
			if s.proposal == nil && notice != nil && !notice.has_acknowledged_at &&
			   slice.contains(actions, .Continue_Anyway) {
				choice.command = .Acknowledge
			}
		case .Key_Package:
		}
		return choice
	}
	return choice
}

@(private)
Account_Setup :: enum {Complete, Pending, Unknown}

// Indexed like the accompanying MDK list. Read checkpoints on its worker
// (or during startup), never while adopting the rows in a frame.
@(private)
account_setup_read :: proc(
	client: ^marmot.Client,
	accounts: ^marmot.Account_Summary_List,
) -> []Account_Setup {
	if accounts == nil {return nil}
	result := make([]Account_Setup, accounts.len, reload_allocator())
	for row, i in accounts.items[:accounts.len] {
		if !row.local_signing || row.running || row.unlinked {continue}
		setup: ^marmot.Onboarding_Snapshot
		if marmot.onboarding_snapshot(client, row.account_id_hex, &setup) != .OK {
			result[i] = .Unknown
		} else if setup != nil && (!setup.ready || setup.cancellation_pending) {
			result[i] = .Pending
		}
		if setup != nil {marmot.onboarding_snapshot_free(setup)}
	}
	return result
}

@(private)
import_prior_state :: proc(job: ^Auth_Job, before: ^marmot.Account_Summary_List, setup: []Account_Setup) {
	job.first_import = true
	job.remove_on_cancel = true
	if before == nil {return}
	for row, i in before.items[:before.len] {
		if string(row.account_id_hex) != job.hex {continue}
		job.first_import = false
		job.remove_on_cancel = setup[i] == .Pending
		return
	}
}

@(private)
import_should_cancel :: proc(job: ^Auth_Job) -> bool {
	if job.cancelled {return true}
	if job.setup_command != .Begin || job.err == "" {return false}
	for state in job.setup.steps[:job.setup.steps_len] {
		if state.status == .Passed || state.status == .Skipped {continue}
		return state.status == .Pending
	}
	return false
}

@(private)
import_cancel :: proc(
	job: ^Auth_Job,
	cancel := marmot.cancel_onboarding,
	remove := marmot.remove_account,
) {
	id := job.setup.account_id_hex
	// Cancel archives the checkpoint but leaves a sign-in shortcut in the
	// vault. Only retain that shortcut for a previously completed account.
	if cancel(job.client, id) != .OK ||
	   (job.remove_on_cancel && remove(job.client, id) != .OK) {
		delete(job.err)
		job.err = strings.clone(tr("Couldn't cancel account setup. Please try again."))
	}
}

@(private)
import_setup_worker :: proc(job: ^Auth_Job) {
	client := job.client
	if job.setup_command == .Begin {
		before: ^marmot.Account_Summary_List
		known := marmot.list_accounts(client, &before) == .OK
		defer if before != nil {marmot.account_summary_list_free(before)}
		if !known {
			job.err = strings.clone(tr("Couldn't check saved accounts. Please try again."))
			return
		}
		prior := account_setup_read(client, before)
		defer delete(prior, reload_allocator())
		auth_stage_set(job, .Check_Setup)
		key := strings.clone_to_cstring(job.nsec, context.temp_allocator)
		status := marmot.begin_onboarding(
			client, key,
			raw_data(DEFAULT_RELAYS), uint(len(DEFAULT_RELAYS)),
			raw_data(ONBOARDING_RELAYS), uint(len(ONBOARDING_RELAYS)),
			nil, 0, &job.setup,
		)
		mem.zero_slice(transmute([]u8)string(key))
		if status != .OK || job.setup == nil {
			detail := marmot.last_error()
			defer delete(detail)
			job.err = strings.clone(tr("Couldn't start account setup. Double-check your key and try again."))
			auth_check_unlinked(job, status, detail)
			return
		}
		session_string_forget(&job.nsec)
		job.hex = strings.clone(string(job.setup.account_id_hex))
		import_prior_state(job, before, prior)
	}
	s := job.setup
	id := s.account_id_hex
	if job.setup_command == .Cancel {
		import_cancel(job)
		return
	}
	next: ^marmot.Onboarding_Snapshot
	status: marmot.Status
	choice := import_choice(s)
	if job.setup_command != .Begin && job.setup_command != choice.command &&
	   !(job.setup_command == .Retry && choice.retry) {
		job.err = strings.clone(tr("Couldn't confirm this step. Please try again."))
		return
	}
	switch job.setup_command {
	case .Begin:
		status = marmot.run_onboarding(client, id, &next)
	case .Skip:
		status = marmot.continue_onboarding_without(client, id, choice.step, &next)
	case .Preview:
		status = marmot.propose_onboarding_recommended_relays(client, id, choice.step, &next)
	case .Retry:
		status = marmot.retry_onboarding_step(client, id, choice.step, &next)
	case .Publish:
		if s.recovery_epoch != nil {
			status = marmot.approve_onboarding_repair_in_epoch(client, id, s.revision, s.recovery_epoch, &next)
		} else {
			status = marmot.approve_onboarding_repair(client, id, s.revision, &next)
		}
	case .Acknowledge:
		if s.recovery_epoch != nil {
			status = marmot.acknowledge_onboarding_single_device_in_epoch(client, id, s.revision, s.recovery_epoch, &next)
		} else {
			status = marmot.acknowledge_onboarding_single_device(client, id, s.revision, &next)
		}
	case .Cancel, .Blocked:
	}
	if status != .OK || next == nil || string(next.account_id_hex) != job.hex {
		if next != nil {marmot.onboarding_snapshot_free(next)}
		job.err = strings.clone(tr("Couldn't finish account setup. Please try again."))
		return
	}
	marmot.onboarding_snapshot_free(s)
	job.setup = next
}

@(private)
import_review :: proc(s: ^marmot.Onboarding_Snapshot, err: string) {
	choice := import_choice(s)
	title := tr("Review account setup")
	switch choice.step {
	case .Relays: title = tr("Outbox relays")
	case .Inbox_Relays: title = tr("Inbox relays")
	case .Single_Device: title = tr("Check your other installations")
	case .Key_Package: title = tr("Your key package")
	case .Profile: title = tr("Your profile")
	case .Follows: title = tr("Your follows")
	}
	nendo.text(title, {font = FONT_TITLE, size = 18, color = TEXT})
	caption :: proc(label: string) {
		nendo.text(label, {font = FONT_BODY, size = 13, color = TEXT_DIM, align = .Center})
	}
	caption(short_hex(string(s.account_id_hex)))
	label: string
	#partial switch choice.command {
	case .Skip:
		caption(tr("This optional list or profile is unavailable. You can continue without publishing it."))
		label = tr("Skip this step")
	case .Preview:
		caption(tr("No working list was confirmed. Review the default relays before publishing changes."))
		label = tr("Review default relays")
	case .Publish:
		p := s.proposal
		if p.inconclusive {
			caption(tr("Discovery was incomplete. Publishing may replace a list that could not be found."))
		}
		caption(choice.step == .Inbox_Relays ? tr("Proposed inbox relays") : tr("Proposed read relays"))
		for url in p.read_relays[:p.read_relays_len] {caption(string(url))}
		if choice.step == .Relays {
			caption(tr("Proposed write relays"))
			for url in p.write_relays[:p.write_relays_len] {caption(string(url))}
		}
		label = tr("Publish relay list")
	case .Acknowledge:
		notice := s.single_device_notice
		label = tr("Continue anyway")
		if notice.discovery == .Other_Installation_Possible {
			caption(tr("This account may already be in use on another installation."))
		} else if notice.discovery == .None_Found && notice.discovery_complete {
			caption(tr("No other installation was found."))
			label = tr("Continue")
		} else {
			caption(tr("Other installations could not be ruled out."))
		}
		caption(tr("Continuing publishes a key package for this installation. Your chats stay separate. To share chats with another installation, cancel and link devices instead."))
	case .Blocked:
		if choice.step == .Key_Package && choice.retry {
			caption(tr("Try again to publish a key package for this installation."))
		} else {
			caption(tr("Couldn't confirm this step. Please try again."))
		}
	}
	if err != "" {nendo.text(err, {font = FONT_BODY, size = 14, color = DANGER})}
	if label != "" {login_big_button("ImportContinue", label, true)}
	if choice.retry {login_big_button("ImportRetry", tr("Try again"), label == "")}
	login_big_button("LoginCancel", tr("Cancel sign-in"), false)
}
