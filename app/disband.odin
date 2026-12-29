package main

import marmot "../marmot"
import "core:strings"
import "nendo"

@(private)
Disband_State :: enum {None, Pending, Failed, Disbanded}

@(private)
Disband_Option :: enum {None, Blocked, Enable, Disband}

@(private)
disband_state :: proc(row: ^marmot.Chat_List_Row) -> Disband_State {
	if row.lifecycle_state == .DISBANDED {return .Disbanded}
	if row.disbanding {return .Pending}
	if row.disband_request == nil {return .None}
	return row.disband_request.tag == .Failed ? .Failed : .Pending
}

@(private)
disband_option :: proc(state: ^marmot.Group_Management_State) -> Disband_Option {
	if state == nil ||
	   !state.is_self_admin ||
	   state.lifecycle_state != .STABLE ||
	   state.leave_request_pending ||
	   state.disbanding ||
	   state.disband_request != nil {return .None}
	if state.disbanding_enabled {
		return state.can_disband ? .Disband : .None
	}
	if state.has_disbanding_blockers {return .Blocked}
	return state.can_enable_disbanding ? .Enable : .None
}

@(private)
disband_option_read :: proc(client: ^marmot.Client, account, group: cstring) -> Disband_Option {
	state: ^marmot.Group_Management_State
	status := marmot.group_management_state(client, account, group, &state)
	if state == nil {return .None}
	defer marmot.group_management_state_free(state)
	if status != .OK {return .None}
	return disband_option(state)
}

@(private)
disband_run :: proc(job: ^Account_Job, account, group: cstring) {
	if job.kind == .Acknowledge_Disband {
		acknowledged: bool
		if marmot.acknowledge_disband_failure(job.client, account, group, &acknowledged) != .OK {
			job.error = strings.clone(tr("Couldn't dismiss the failed request. Please try again."))
		}
		return
	}

	// Recheck after confirmation. An opt-in must never turn into a disband
	// if another admin has already enabled it.
	option := disband_option_read(job.client, account, group)
	if job.kind == .Enable_Disbanding && option == .Enable {
		result: ^marmot.Group_Mutation_Result
		status := marmot.enable_group_disbanding(job.client, account, group, &result)
		if result != nil {marmot.group_mutation_result_free(result)}
		if status != .OK {
			job.error = strings.clone(tr("Couldn't enable disbanding. Review your group settings."))
		}
	} else if job.kind == .Disband && option == .Disband {
		request: ^marmot.Disband_Request
		status := marmot.disband_group(job.client, account, group, &request)
		if status != .OK || request == nil || request.tag == .Failed {
			job.error = strings.clone(tr("Couldn't disband the group. Review your group settings."))
		}
		if request != nil {marmot.disband_request_free(request)}
	} else {
		job.error = strings.clone(tr("This action is unavailable. Review your group settings."))
	}
}

@(private)
disband_complete :: proc(ui: ^Ui_State, job: ^Account_Job) {
	if ui.account_ref != job.account || account_revoked(ui, job.account) {return}
	chat_list_request(ui)
	if job.error != "" {set_status(ui, strings.clone(job.error), .Error)}
	if ui.selected < 0 || ui.chats[ui.selected].group_id != job.group {return}
	chat := &ui.chats[ui.selected]
	// Acceptance is not completion. Only a runtime row can mark the
	// group disbanded, or restore writing after a failed request.
	if job.kind == .Disband && job.error == "" && chat.disband == .None {
		chat.disband = .Pending
		close_reinitialized_composer(ui)
	}
	if ui.show_members {load_members(job.client, ui)}
	if job.kind == .Enable_Disbanding && job.error == "" {
		set_status(ui, tr("Disbanding enabled. The group is still active."), .Info)
	}
}

@(private)
disband_settings :: proc(ui: ^Ui_State) -> Disband_Option {
	if !ui.show_members || ui.info_tab != .Settings ||
	   ui.selected < 0 || ui.selected >= len(ui.chats) ||
	   !self_is_admin(ui, require_current = true) {return .None}
	chat := &ui.chats[ui.selected]
	if chat.conversation_kind != .GROUP || chat.group_id == "" ||
	   !chat.accepted || !chat.stable || chat.archived || chat.disband != .None ||
	   chat.group_id == ui.notes_primary || notes_have_group(ui, chat.group_id) ||
	   conversation_deleting(ui.account_ref, chat.group_id) {return .None}
	for action in ui.undo_actions {
		if action.kind == .Leave_Group && action.account == ui.account_ref &&
		   action.group == chat.group_id {return .None}
	}
	return ui.disband_option
}

@(private)
disband_card :: proc(ui: ^Ui_State, card: nendo.Box) {
	if ui.selected >= 0 && disband_read_only(ui.chats[ui.selected]) {
		if nendo.box(nendo.id("DisbandStatus"))(card) {
			nendo.text(disband_status(ui.chats[ui.selected].disband), {font = FONT_BODY, size = 13, color = TEXT})
		}
		return
	}
	option := disband_settings(ui)
	if option == .None {return}
	if nendo.box(nendo.id("DisbandCard"))(card) {
		if option == .Blocked {
			row_labels(
				tr("Group disbanding"),
				tr("Every member's devices must support disbanding before you can enable it."),
			)
		} else if option == .Enable {
			row_labels(
				tr("Group disbanding"),
				tr("Allow admins to end this group for everyone."),
			)
			micro_button("EnableDisbanding", tr("Enable disbanding"))
		} else {
			row_labels(tr("Disband group"), tr("End this group for everyone, not just you."), DANGER)
			micro_button("DisbandGroup", tr("Disband group"), DANGER)
		}
	}
}

@(private)
disband_confirmed :: proc(ui: ^Ui_State, c: Confirm) -> bool {
	if c.account != ui.account_ref || c.account == "" {return false}
	option := disband_settings(ui)
	return ((option == .Enable && c.kind == .Enable_Disbanding) ||
	        (option == .Disband && c.kind == .Disband)) &&
	       ui.chats[ui.selected].group_id == c.group
}

@(private)
disband_read_only :: proc(chat: Chat_Row_Ui, permanent_only := false) -> bool {
	return chat.disband == .Disbanded || (!permanent_only && chat.disband == .Pending)
}

@(private)
disband_status :: proc(state: Disband_State) -> string {
	return state == .Pending ? tr("Disbanding this group…") : tr("This group has been disbanded.")
}

@(private)
disband_failure :: proc() {
	if nendo.box(nendo.id("DisbandFailure"))(
	{width = nendo.grow(), direction = single_pane() ? .Column : .Row,
	 padding = nendo.pad(12), gap = 8, color = CARD},
	) {
		row_labels(tr("Disbanding failed"), tr("You're no longer an admin or member of this group."))
		micro_button("DismissDisbandFailure", tr("Dismiss"))
	}
}
