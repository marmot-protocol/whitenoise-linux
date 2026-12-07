package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

@(test)
notes_replies_keep_native_group :: proc(t: ^testing.T) {
	if !test_isolated("notes_replies_keep_native_group") {return}
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	old_job, old_page, old_ticket, old_prefs := timeline_job, timeline_page, send_ticket, g_prefs
	defer {timeline_job, timeline_page, send_ticket, g_prefs = old_job, old_page, old_ticket, old_prefs}
	ui := Ui_State{account_ref = "notes-action-account", notes_primary = "primary"}
	ui.prefs.reduce_motion = true
	g_prefs = &ui.prefs
	append(&ui.notes_groups, "primary", "older")
	append(&ui.chats, Chat_Row_Ui{group_id = "primary"}, Chat_Row_Ui{group_id = "other"})
	defer {
		clear_reply(&ui)
		jump_clear(&ui)
		delete(ui.gs_flash_id); delete(ui.gs_flash_group)
		for &p in ui.pending {free_pending(&p)}
		delete(ui.pending); delete(ui.chats); delete(ui.notes_groups); delete(ui.thread_stack)
	}
	job := Timeline_Work{
		account = "notes-action-account", group = "primary", sources = []cstring{"primary", "older"},
	}
	defer {thread_clear(&ui); delete(job.thread_request.parent)}
	wrong_root := marmot.Timeline_Message_Record{message_id_hex = "original", group_id_hex = "primary"}
	page := marmot.Timeline_Page{messages = &wrong_root, messages_len = 1}
	timeline_job, timeline_page = &job, nil

	queue_send(&ui, nil, "New note")
	start_reply(&ui, Msg_Ui{id = "original", group = "older"})
	timeline_page = &page
	messages_rebind(&ui)
	queue_send(&ui, nil, "Reply after paging")
	thread_push(&ui, "original", "other")
	testing.expect_value(t, thread_cur(&ui), "")
	thread_push(&ui, "original", "older")
	testing.expect_value(t, string(job.thread_request.parent), "original")
	testing.expect_value(t, string(job.thread_request.group), "older")
	timeline_page = nil
	thread_check_placement(&ui)
	testing.expect_value(t, string(job.thread_request.group), "older")
	job.thread_result = {job.thread_request.revision, .Ready}
	timeline_drain(&ui, nil)
	queue_send(&ui, nil, "Thread reply")

	testing.expect_value(t, len(ui.pending), 3)
	if len(ui.pending) != 3 {return}
	testing.expect_value(t, ui.pending[0].group_id, "primary")
	testing.expect_value(t, ui.pending[1].group_id, "older")
	testing.expect_value(t, ui.pending[1].reply_to, "original")
	testing.expect_value(t, ui.pending[2].group_id, "older")
	testing.expect_value(t, ui.pending[2].thread, "original")
	testing.expect_value(t, ui.pending[2].reply_to, "")
	testing.expect(t, pending_in_timeline(&ui, ui.pending[1]))
	ui.selected = 1
	testing.expect(t, !pending_in_timeline(&ui, ui.pending[1]))
}

@(test)
notes_attachment_and_forward_keep_native_group :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	old_job, old_page := timeline_job, timeline_page
	defer {timeline_job, timeline_page = old_job, old_page}
	ui := Ui_State{
		account_ref = "notes-media-account",
		notes_primary = "primary",
		fwd_source = "older",
		fwd_msg = "original",
	}
	append(&ui.notes_groups, "primary", "older")
	append(&ui.chats, Chat_Row_Ui{group_id = "primary"})
	append(&ui.messages, Msg_Ui{id = "original", group = "primary"}, Msg_Ui{id = "original", group = "older"})
	defer {delete(ui.notes_groups); delete(ui.chats); delete(ui.messages)}
	job := Timeline_Work{
		account = "notes-media-account", group = "primary", sources = []cstring{"primary", "older"},
	}
	primary, older: marmot.Media_Attachment_Outcome
	primary.tag, older.tag = .ACCEPTED, .ACCEPTED
	primary.body.accepted.reference.file_name = "primary.png"
	older.body.accepted.reference.file_name = "older.png"
	records := [2]marmot.Timeline_Message_Record{
		{message_id_hex = "original", group_id_hex = "primary", media = &primary, media_len = 1},
		{message_id_hex = "original", group_id_hex = "older", media = &older, media_len = 1},
	}
	page := marmot.Timeline_Page{messages = raw_data(records[:]), messages_len = len(records)}
	timeline_job, timeline_page = &job, &page

	for record, i in records {
		ui.fwd_source = string(record.group_id_hex)
		ref, retained := held_media_ref(&ui, ui.fwd_source, "original", 0)
		testing.expect(t, retained && ref == &record.media[0].body.accepted.reference)
		testing.expect_value(t, forward_source(&ui), i)
		forward := forward_snapshot(&ui, nil)
		defer forward_free(forward)
		if testing.expect(t, !forward.invalid && len(forward.refs) == 1) {
			testing.expect_value(t, string(forward.refs[0].file_name), string(record.media[0].body.accepted.reference.file_name))
		}
	}
}

@(test)
notes_edit_ack_keeps_its_source_outside_window :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	ui := Ui_State{account_ref = "notes-action-account", notes_primary = "primary"}
	append(&ui.notes_groups, "primary", "older")
	append(&ui.chats, Chat_Row_Ui{group_id = "primary"})
	append(&ui.messages, Msg_Ui{id = "same", group = "primary"})
	defer {
		clear_edit_target(&ui)
		delete(ui.chats); delete(ui.notes_groups); delete(ui.messages); delete(ui.compose)
	}
	set_edit_target(&ui, Msg_Ui{id = "same", group = "older"})
	ed_set(&ui, &ui.compose, "submitted")
	messages_rebind(&ui)
	complete :: proc(group: string) -> Op_Done {
		return {account = strings.clone("notes-action-account"), group = strings.clone(group), target = strings.clone("same"), content = strings.clone("submitted")}
	}
	edit_complete(&ui, complete("primary"))
	testing.expect_value(t, string(ui.compose[:]), "submitted")
	edit_complete(&ui, complete("older"))
	testing.expect_value(t, ui.editing, "")
	testing.expect_value(t, string(ui.compose[:]), "")
}
