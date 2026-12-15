package main

import marmot "../marmot"
import "core:slice"
import "core:strings"

@(private)
NOTES_TITLE :: "Notes to self"
@(private = "file")
NOTES_DRAFT_HOLD :: "@notes"

@(private)
notes_have_group :: proc(ui: ^Ui_State, group: string) -> bool {
	return slice.contains(ui.notes_groups[:], group)
}

@(private)
notes_unverified :: proc(ui: ^Ui_State, group: string) -> bool {
	return(
		ui.notes_incomplete &&
		group != "" &&
		(notes_have_group(ui, group) ||
				ui.prefs.notes_group == group ||
				ui.prefs.notes_known[draft_key(ui.account_ref, group)]) \
	)
}

@(private)
notes_destination :: proc(ui: ^Ui_State, group: string) -> string {
	return notes_have_group(ui, group) ? ui.notes_primary : group
}

@(private)
notes_sources :: proc(ui: ^Ui_State) -> []string {
	if ui.selected < 0 ||
	   ui.selected >= len(ui.chats) ||
	   ui.chats[ui.selected].group_id != ui.notes_primary {return nil}
	return ui.notes_groups[:]
}

@(private)
notes_clear :: proc(ui: ^Ui_State) {
	delete(ui.notes_reinitialized)
	ui.notes_reinitialized = {}
	for id in ui.notes_groups {delete(id)}
	delete(ui.notes_groups)
	if ui.notes_archive.group_id != "" {chat_free(ui.notes_archive)}
	ui.notes_archive = {}
	ui.notes_groups, ui.notes_primary = {}, ""
	ui.notes_incomplete = false
}

@(private)
Notes_Probe :: struct {
	updated, activity: u64,
	solo:              bool,
}

@(private)
notes_probes_free :: proc(probes: ^map[string]Notes_Probe) {
	for id in probes^ {delete(id)}
	delete(probes^)
	probes^ = nil
}

// A linked device can recognize a rename without that device's settings.
@(private = "file")
notes_previous_title :: proc(job: ^Chat_List_Work, group: cstring) -> (found, read: bool) {
	query := marmot.Timeline_Message_Query {
		group_id_hex      = group,
		search            = NOTES_TITLE,
		has_limit         = true,
		limit             = TL_PAGE,
		search_wall_clock = true,
	}
	for {
		page: ^marmot.Timeline_Page
		if marmot.timeline_messages(job.client, job.account, &query, &page) !=
		   .OK {return false, false}
		defer marmot.timeline_page_free(page)
		for &record in page.messages[:page.messages_len] {
			event := record.group_system
			if event != nil &&
			   event.provenance == .Authenticated_Group_State &&
			   string(event.system_type) == "group_renamed" &&
			   string(event.old_name) == NOTES_TITLE {return true, true}
		}
		if !page.has_more_before || page.messages_len == 0 {return false, true}
		first := &page.messages[0]
		query.has_before, query.before = true, first.timeline_at
		query.before_message_id = strings.clone_to_cstring(
			string(first.message_id_hex),
			context.temp_allocator,
		)
	}
}

// The title is only a legacy discovery hint. Confirm that every leaf belongs
// to the same account before treating a group as a private notepad.
@(private)
notes_find :: proc(
	job: ^Chat_List_Work,
	rows: ^marmot.Presented_Chat_List,
) -> (
	found: [dynamic]^marmot.Chat_List_Row,
	complete: bool,
) {
	if rows == nil {return nil, false}
	complete = true
	account := string(job.account)
	for &presented in rows.rows[:rows.rows_len] {
		row := &presented.row
		id := string(row.group_id_hex)
		if row.pending_confirmation ||
		   row.leave_request_pending ||
		   row.disbanding ||
		   row.self_membership != .MEMBER ||
		   row.lifecycle_state == .DISBANDED ||
		   row.conversation_kind == .DIRECT {continue}
		identified := string(row.group_name) == NOTES_TITLE || job.notes_known[id]
		if !identified {
			if row.group_name == nil || string(row.group_name) == "" {continue}
			if probe, known := job.notes_probes[id];
			   known &&
			   probe.updated == row.updated_at &&
			   (!probe.solo || probe.activity == row.activity_sort_at) {continue}
		}
		if id not_in job.members {
			list: ^marmot.Group_Member_Record_List
			if marmot.group_members(job.client, job.account, row.group_id_hex, &list) != .OK ||
			   list == nil {complete &&= !identified; continue}
			ids := make([]string, list.len)
			for member, i in list.items[:list.len] {ids[i] = strings.clone(string(member.member_id_hex))}
			marmot.app_group_member_record_list_free(list)
			job.members[strings.clone(id)] = ids
		}
		ids := job.members[id]
		if len(ids) == 0 {complete &&= !identified; continue}
		solo := true
		for member in ids {solo &&= member == account}
		if solo && !identified {
			found, read := notes_previous_title(job, row.group_id_hex)
			if !read {complete = false; continue}
			identified = found
		}
		if solo && identified {
			append(&found, row)
		} else if job.notes_known[id] {
			append(&job.notes_shared, id)
		} else if !identified {
			probe := Notes_Probe{row.updated_at, row.activity_sort_at, solo}
			if id in job.notes_probes {
				job.notes_probes[id] = probe
			} else {
				job.notes_probes[strings.clone(id)] = probe
			}
		}
	}
	// Group IDs, unlike local creation and activity timestamps, agree on every device.
	slice.sort_by(found[:], proc(a, b: ^marmot.Chat_List_Row) -> bool {
		return string(a.group_id_hex) < string(b.group_id_hex)
	})
	return
}

@(private)
notes_adopt :: proc(ui: ^Ui_State, job: ^Chat_List_Work) -> bool {
	rows := job.notes_rows[:]
	defer {
		clear(&ui.notes_reinitialized)
		for row, i in rows {
			if row.lifecycle_state == .REINITIALIZED {
				append(&ui.notes_reinitialized, ui.notes_groups[i])
			}
		}
	}
	same := len(rows) == len(ui.notes_groups)
	if same {
		for row, i in rows {same &&= string(row.group_id_hex) == ui.notes_groups[i]}
	}
	if same && len(job.notes_shared) == 0 {return false}
	destination := len(rows) == 0 ? NOTES_DRAFT_HOLD : string(rows[0].group_id_hex)
	open :=
		ui.selected >= 0 &&
		ui.selected < len(ui.chats) &&
		ui.chats[ui.selected].group_id == destination &&
		ui.editing == ""
	if open {
		stash_draft(ui)
		stash_staged(ui)
	}
	defer if open {
		key := draft_key(ui.account_ref, destination)
		ed_set(ui, &ui.compose, ui.drafts[key])
		ui.staged = staged_draft_take(ui, key)
	}
	for id in job.notes_shared {
		notes_keep_draft(ui, id, destination)
		key, known := delete_key(&ui.prefs.notes_known, draft_key(ui.account_ref, id))
		delete(key)
		ui.settings_dirty ||= known
		if ui.prefs.notes_group ==
		   id {delete(ui.prefs.notes_group); ui.prefs.notes_group = ""; ui.settings_dirty = true}
	}
	if same {return false}
	for id in ui.notes_groups {notes_keep_draft(ui, id, destination)}
	if len(rows) > 0 {
		notes_keep_draft(ui, NOTES_DRAFT_HOLD, destination)
		for row in rows {
			id := string(row.group_id_hex)
			if !notes_have_group(ui, id) {notes_keep_draft(ui, id, destination)}
		}
	}
	notes_clear(ui)
	if len(rows) == 0 {return true}
	for row in rows {
		id := string(row.group_id_hex)
		key := draft_key(ui.account_ref, id)
		if !ui.prefs.notes_known[key] {
			if len(ui.notes_groups) == 0 && id != ui.prefs.notes_group && !ui.prefs.pinned[id] {
				ui.prefs.pinned[strings.clone(id)] = true
			}
			ui.prefs.notes_known[strings.clone(key)] = true
			ui.settings_dirty = true
		}
		if ui.prefs.notes_group == id {delete(ui.prefs.notes_group); ui.prefs.notes_group = ""}
		append(&ui.notes_groups, strings.clone(id))
	}
	ui.notes_primary = ui.notes_groups[0]
	return true
}

@(private)
notes_cache_archive :: proc(ui: ^Ui_State, job: ^Chat_List_Work) {
	if ui.notes_archive.group_id != "" {chat_free(ui.notes_archive)}
	ui.notes_archive = {}
	if len(job.notes_rows) == 0 || !job.notes_rows[0].archived {return}
	for &row in job.rows.rows[:job.rows.rows_len] {
		if &row.row == job.notes_rows[0] {
			ui.notes_archive = chat_work_row_to_ui(job, &row)
			return
		}
	}
}

@(private)
notes_keep_draft :: proc(ui: ^Ui_State, old_group, group: string) {
	if old_group == group {return}
	old_key := draft_key(ui.account_ref, old_group)
	new_key := draft_key(ui.account_ref, group)
	key, old := delete_key(&ui.drafts, old_key)
	delete(key)
	ui.settings_dirty ||= old != ""
	if old != "" {
		if current, exists := ui.drafts[new_key]; exists {
			ui.drafts[new_key] = strings.concatenate({old, "\n\n", current})
			delete(current); delete(old)
		} else {
			ui.drafts[strings.clone(new_key)] = old
		}
	}
	staged := staged_draft_take(ui, old_key)
	if len(staged) > 0 {
		current := staged_draft_take(ui, new_key)
		append(&staged, ..current[:])
		delete(current)
		ui.staged_drafts[strings.clone(new_key)] = staged
	}
}

@(private)
notes_create_or_open :: proc(job: ^Account_Job) {
	list := &job.chat_list
	chat_list_read(list)
	if list.err != "" || !list.notes_complete {
		job.error = strings.clone(tr("Couldn't look up your notes. Please try again."))
		return
	}
	if len(list.notes_rows) > 0 {return}
	created: ^marmot.Group_Creation_Result
	status := marmot.create_group(job.client, list.account, NOTES_TITLE, nil, 0, "", &created)
	if created != nil {
		job.result = strings.clone(string(created.group_id_hex))
		marmot.group_creation_free(created)
	}
	if status != .OK || job.result == "" {
		job.error = strings.clone(tr("Couldn't create your notes. Please try again."))
	}
}

@(private)
notes_open_selected :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if ui.notes_primary == "" || ui.notes_incomplete {return false}
	return select_by_id(ui, client, ui.notes_primary)
}

@(private)
open_notes :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.new_chat_open {close_new_chat(ui)}
	ui.page, ui.focus = .Chats, .Compose
	if notes_open_selected(ui, client) || ui.notes_open_pending {return}
	for job in account_jobs {if job.account == ui.account_ref && job.kind == .Open_Notes {return}}
	job := account_job_new(ui, client, .Open_Notes); if job == nil {return}
	job.chat_list.client = client
	job.chat_list.account = strings.clone_to_cstring(job.account)
	job.chat_list.revision = chat_list_revision
	chat_list_snapshot(&job.chat_list, ui)
	account_job_start(job)
}
