package main

import marmot "../marmot"
import "core:fmt"
import "core:strings"

@(private)
failed_edits: [dynamic]Op_Done

@(private)
queue_edit :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.edit_ticket != 0 || ui.selected < 0 || ui.editing == "" {return}
	group := message_group(ui, ui.editing_group)
	if group == "" {return}
	for msg in ui.messages {
		if msg.id == ui.editing &&
		   message_group(ui, msg.group) == group &&
		   !message_can_edit(msg) {return}
	}
	ui.edit_ticket = spawn_op(
		ui,
		client,
		.Edit,
		ui.editing,
		string(ui.compose[:]),
		source_group = group,
	)
}

@(private)
edit_complete :: proc(ui: ^Ui_State, done: Op_Done) {
	if ui.edit_ticket == done.ticket {ui.edit_ticket = 0}
	if done.err != "" {
		if done.status == .EVENT_TOO_LARGE {
			set_status(ui, strings.clone(tr("Couldn't save the edit. Shorten it and try again.")), .Error)
		} else {
			set_status(
				ui,
				fmt.aprintf("%s %s", tr("Couldn't save the edit. Please try again."), tr(done.err)),
				.Error,
			)
		}
		append(&failed_edits, done) // switching chats must not discard a failed edit
		return
	}
	if ui.account_ref == done.account &&
	   ui.selected >= 0 &&
	   message_group(ui, ui.editing_group) == done.group &&
	   ui.editing == done.target &&
	   string(ui.compose[:]) == done.content {
		timestamp_picker_close(ui)
		clear_edit_target(ui)
		ed_set(ui, &ui.compose, ui.drafts[draft_key(done.account, ui.chats[ui.selected].group_id)])
	}
	for i := len(failed_edits) - 1; i >= 0; i -= 1 {
		old := failed_edits[i]
		if old.account == done.account && old.group == done.group && old.target == done.target {
			edit_result_free(old)
			ordered_remove(&failed_edits, i)
		}
	}
	edit_result_free(done)
}

@(private)
edit_restore :: proc(ui: ^Ui_State) {
	if ui.selected < 0 {return}
	for i := len(failed_edits) - 1; i >= 0; i -= 1 {
		done := failed_edits[i]
		if done.account == ui.account_ref &&
		   timeline_group_matches(ui, done.group) &&
		   !message_group_reinitialized(ui, done.group) {
			for msg in ui.messages {
				if msg.id == done.target &&
				   message_group(ui, msg.group) == done.group &&
				   message_can_edit(msg) &&
				   thread_contains(ui, msg.thread_of, done.group) {
					timestamp_picker_close(ui)
					set_edit_target(ui, msg)
					ed_set(ui, &ui.compose, done.content)
					return
				}
			}
		}
	}
}

@(private)
edit_result_free :: proc(done: Op_Done) {
	delete(done.account); delete(done.group); delete(done.target)
	delete(done.content); delete(done.err)
}
