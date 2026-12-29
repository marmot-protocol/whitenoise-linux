package main

import marmot "../marmot"
import "core:fmt"
import "core:strings"
import "core:thread"
import "nendo"
import rl "sdlrl"

@(private)
Recovery_Action :: enum {Read, Retry, Rejoin, Decline}

@(private)
Chat_Recovery :: struct {
	job:     ^Recovery_Job,
	dirty:   bool,
	refresh: f64,
	index:   uint,
	pressed: Recovery_Action,
	ready:   bool,
}

@(private)
Recovery_Job :: struct {
	worker:               ^thread.Thread,
	client:               ^marmot.Client,
	account, group:       cstring,
	action:               Recovery_Action,
	status, next_status:  ^marmot.Group_Recovery_Status,
	offer:                marmot.Group_Rejoin_Invitation,
	parked, next_parked:  bool,
	failed:               bool,
}

@(private)
recovery_group :: proc(ui: ^Ui_State) -> string {
	if ui.page != .Chats || ui.account_ref == "" || account_revoked(ui, ui.account_ref) {return ""}
	group := message_group(ui)
	if group == "" {return ""}
	chat := &ui.chats[ui.selected]
	if chat.pending || chat.archived || chat.reinitialized ||
	   conversation_deleting(ui.account_ref, group) {
		return ""
	}
	return group
}

@(private)
recovery_current :: proc(ui: ^Ui_State) -> bool {
	job := ui.recovery.job
	return job != nil && string(job.account) == ui.account_ref && string(job.group) == recovery_group(ui)
}

// The selected offer borrows both id and token from the same MDK snapshot.
// Only this worker can replace it, and only after the decision returns.
@(private)
recovery_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	job := (^Recovery_Job)(t.data)
	client, account, group := job.client, job.account, job.group
	result: ^marmot.Group_Recovery_Status
	switch job.action {
	case .Read:
	case .Retry:
		summary: ^marmot.Send_Summary
		job.failed = marmot.retry_group_convergence(client, account, group, &summary) != .OK
		marmot.send_summary_free(summary)
	case .Rejoin:
		job.failed = marmot.confirm_group_rejoin(
			client, account, job.offer.welcome_id_hex, job.offer.local_state_token, &result,
		) != .OK
	case .Decline:
		job.failed = marmot.decline_group_rejoin(client, account, job.offer.welcome_id_hex) != .OK
	}
	job.offer = {}
	if result == nil && marmot.group_recovery_status(client, account, group, &result) != .OK {
		result = nil
	}
	if result != nil && string(result.group_id_hex) == string(group) {
		job.next_status = result
	} else {
		marmot.group_recovery_status_free(result)
	}
	state: ^marmot.Group_Mls_State_Head
	if marmot.group_mls_state(client, account, group, &state) == .OK && state != nil {
		job.next_parked = state.convergence_parked
		marmot.app_group_mls_state_free(state)
	}
}

@(private)
recovery_stop :: proc(r: ^Chat_Recovery) {
	if job := r.job; job != nil {
		if job.worker != nil {
			thread.join(job.worker)
			thread.destroy(job.worker)
		}
		marmot.group_recovery_status_free(job.status)
		marmot.group_recovery_status_free(job.next_status)
		delete(job.account)
		delete(job.group)
		free(job)
	}
	r^ = {}
}

@(private)
recovery_start :: proc(r: ^Chat_Recovery, action: Recovery_Action) {
	job := r.job
	r.pressed, r.ready, r.dirty = .Read, false, false
	job.action, job.failed = action, false
	job.worker = thread.create(recovery_worker)
	job.worker.data = job
	thread.start(job.worker)
}

@(private)
recovery_tick :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	r := &ui.recovery
	job := r.job
	if job != nil && job.worker != nil {
		if !thread.is_done(job.worker) {return}
		thread.join(job.worker)
		thread.destroy(job.worker)
		job.worker = nil
		marmot.group_recovery_status_free(job.status)
		job.status, job.next_status = job.next_status, nil
		job.parked = job.next_parked
		if recovery_current(ui) {
			if job.failed {
				message := N_("Couldn't retry sync. Please try again.")
				if job.action == .Rejoin {message = N_("Couldn't rejoin. Review the latest invitation and try again.")}
				if job.action == .Decline {message = N_("Couldn't decline the invitation. Please try again.")}
				set_status(ui, strings.clone(tr(message)), .Error)
			} else if job.action == .Rejoin || job.action == .Retry {
				chat_list_request(ui)
				load_timeline(client, ui)
			}
		}
		if job.action != .Read || job.status == nil || r.index >= job.status.rejoin_invitations_len {
			r.index = 0
		}
		r.refresh = rl.GetTime() + 30
	}
	if !recovery_current(ui) || job.client != client {
		recovery_stop(r)
		group := recovery_group(ui)
		if client == nil || group == "" {return}
		r.job = new(Recovery_Job)
		r.job.client = client
		r.job.account = strings.clone_to_cstring(ui.account_ref)
		r.job.group = strings.clone_to_cstring(group)
		r.dirty = true
	}
	if r.dirty || rl.GetTime() >= r.refresh {recovery_start(r, .Read)}
}

@(private)
recovery_offer :: proc(r: ^Chat_Recovery) -> (offer: marmot.Group_Rejoin_Invitation, ok: bool) {
	job := r.job
	if job == nil || job.status == nil || job.status.rejoin_invitations == nil ||
	   r.index >= job.status.rejoin_invitations_len {return}
	offer = job.status.rejoin_invitations[r.index]
	ok = string(offer.welcome_id_hex) != "" && string(offer.local_state_token) != "" &&
	     string(offer.welcomer_account_id_hex) != ""
	return
}

@(private)
recovery_banner :: proc(ui: ^Ui_State) {
	if !recovery_current(ui) {return}
	r := &ui.recovery
	job := r.job
	busy := job.worker != nil && job.action != .Read
	offer, ok := recovery_offer(r)
	if !busy && !ok && !job.parked {return}
	if nendo.box(nendo.id("RecoveryBanner"))(
	{width = nendo.grow(), direction = .Column, padding = nendo.pad(10), gap = 6, color = CARD},
	) {
		if busy {
			label := tr("Retrying sync…")
			if job.action == .Rejoin {label = tr("Rejoining…")}
			if job.action == .Decline {label = tr("Declining invitation…")}
			nendo.text(label, {font = FONT_BODY, size = 13, color = TEXT})
			busy_bar("RecoveryBusy")
			return
		}
		if job.parked {
			if nendo.box()({width = nendo.grow(), gap = 8, align = {y = .Center}}) {
				if nendo.box()({width = nendo.grow()}) {
					nendo.text(
						tr("Sync stopped. Outgoing messages will wait until this chat catches up."),
						{font = FONT_BODY, size = 13, color = TEXT},
					)
				}
				micro_button("RecoveryRetry", tr("Retry"))
			}
		}
		if ok {
			author := string(offer.welcomer_account_id_hex)
			width := max(1, min(CHAT_WIDTH_MAX, page_w(ui)) - 24)
			name := text_ellipsis(sender_label(author), width * 0.45, FONT_TITLE, 14)
			nendo.text(
				fmt.tprintf(tr("%s invited you to rejoin (epoch %d)."), name, offer.epoch),
				{font = FONT_TITLE, size = 14, color = TEXT},
			)
			npub := hex_npub(author)
			defer delete(npub)
			if npub != "" {author = strings.clone(npub, context.temp_allocator)}
			for line in wrapped_lines(author, width, 12, .Plain) {
				nendo.text(
					author[line.start:line.end],
					{font = FONT_BODY, size = 12, color = TEXT_DIM, wrap = .None},
				)
			}
			nendo.text(
				tr("Rejoining replaces this device's group state. Saved messages stay on this device."),
				{font = FONT_BODY, size = 13, color = TEXT},
			)
			if nendo.box()({gap = 6}) {
				micro_button("RecoveryDecline", tr("Decline"))
				micro_button("RecoveryRejoin", tr("Rejoin"), ACCENT)
			}
			if count := job.status.rejoin_invitations_len; count > 1 {
				micro_button("RecoveryNext", fmt.tprintf(tr("Next invitation (%d/%d)"), r.index + 1, count))
			}
		}
	}
}

@(private)
recovery_input :: proc(ui: ^Ui_State, client: ^marmot.Client) -> Recovery_Action {
	r := &ui.recovery
	if !recovery_current(ui) || r.job.worker != nil || r.job.client != client ||
	   ui.show_members || ui.group_files_open {return .Read}
	job := r.job
	offer, ok := recovery_offer(r)
	if !job.parked && !ok {return .Read}
	if ok && job.status.rejoin_invitations_len > 1 && clicked("RecoveryNext") {
		r.index = (r.index + 1) % job.status.rejoin_invitations_len
		r.ready, r.pressed = false, .Read
		return .Read
	}
	if job.parked && clicked("RecoveryRetry") {
		return .Retry
	}
	if !ok {return .Read}
	// Input precedes presentation. Never accept a release over a newly
	// arrived offer, or a press that began on another invitation.
	action := Recovery_Action.Read
	if nendo.pointer_over(nendo.id("RecoveryDecline")) {action = .Decline}
	if nendo.pointer_over(nendo.id("RecoveryRejoin")) {action = .Rejoin}
	if r.ready && mouse_pressed() {r.pressed = action}
	r.ready = true
	if !mouse_released() {return .Read}
	pressed := r.pressed
	r.pressed = .Read
	if action == .Read || action != pressed {return .Read}
	job.offer = offer
	return action
}
