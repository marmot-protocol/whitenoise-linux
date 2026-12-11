package main

import marmot "../marmot"
import "core:fmt"
import "core:strings"
import "core:thread"
import "core:time"

@(private)
Chat_List_Work :: struct {
	worker:           ^thread.Thread,
	client:           ^marmot.Client,
	account:          cstring,
	rows:             ^marmot.Presented_Chat_List,
	previews:         map[string]^marmot.Timeline_Page, // only fallback system pages; keys borrow rows
	reading_previews: map[string]Chat_Preview, // keys borrow rows; preview text is owned
	blocked:          map[string]bool, // owned copy of ui.blocked; the worker must not read Ui_State
	members:          map[string][]string, // group id to member pubkey hex, read only when read_members
	notes_known:      map[string]bool,
	notes_rows:       [dynamic]^marmot.Chat_List_Row, // borrow rows, sorted by group ID
	notes_shared:     [dynamic]string, // verified former Notes groups with another account
	notes_complete:   bool,
	notes_probes:     map[string]Notes_Probe,
	read_members:     bool, // some folder rule looks at membership
	failed_members:   bool,
	folder_facts:     map[string]Folder_Async_Facts,
	read_facts:       Folder_Async_Facts,
	failed_facts:     Folder_Async_Facts,
	include_archived: bool,
	open_archive:     string,
	err:              string,
	revision:         u64,
}

@(private)
chat_list_revision: u64

// Asks for a fresh chat list. drain_live reads it on a worker, and reads
// started before the request cannot replace it. The rail keeps its rows
// until the read lands; an empty rail shows it loading.
@(private)
chat_list_request :: proc(ui: ^Ui_State) {
	chat_list_revision += 1
	ui.chat_list_stale, ui.chat_list_pending = true, true
}

@(private)
folder_draft_reads :: proc(ui: ^Ui_State) -> (members: bool, facts: Folder_Async_Facts) {
	if !ui.folder_open || ui.folder_mode == .Move {return}
	for rule in ui.folder_rules {
		#partial switch rule.kind {
		case .Has_Member, .Fewer_Than, .More_Than:
			members = true
		case .Unread_Mention:
			facts += {.Mention}
		case .Pending_Send:
			facts += {.Pending}
		}
	}
	return
}

@(private)
Folder_Reads :: struct {
	members_attempted: bool,
	members_failed:    bool,
	facts_attempted:   Folder_Async_Facts,
	facts_failed:      Folder_Async_Facts,
}

@(private)
folder_read_status :: proc(job: ^Chat_List_Work) -> Folder_Reads {
	return {
		members_attempted = job.read_members,
		members_failed = job.failed_members,
		facts_attempted = job.read_facts,
		facts_failed = job.err != "" ? job.read_facts : job.failed_facts,
	}
}

@(private = "file")
folder_snapshot_missing :: proc(
	reads: Folder_Reads,
	members: bool,
	facts: Folder_Async_Facts,
) -> bool {
	return (members && !reads.members_attempted) || facts - reads.facts_attempted != {}
}

@(private)
folder_read_sources :: proc(ui: ^Ui_State) -> [2]^Folder_Reads {
	archive := len(ui.archived) > 0 && visible_archive_data(ui)
	return {&ui.chat_folder_reads, archive ? &ui.archive_folder_reads : nil}
}

@(private)
folder_reads_missing :: proc(ui: ^Ui_State, members: bool, facts: Folder_Async_Facts) -> bool {
	for reads in folder_read_sources(ui) {
		if reads != nil && folder_snapshot_missing(reads^, members, facts) {return true}
	}
	return false
}

// The job's own copies of UI state, taken on the UI thread.
@(private)
chat_list_snapshot :: proc(job: ^Chat_List_Work, ui: ^Ui_State) {
	if ui.selected >= 0 && ui.selected < len(ui.chats) && ui.chats[ui.selected].archived {
		job.open_archive = strings.clone(ui.chats[ui.selected].group_id)
	}
	for hex in ui.blocked {job.blocked[strings.clone(hex)] = true}
	if len(ui.prefs.notes_known) > 0 {
		prefix := draft_key(string(job.account), "")
		for key, known in ui.prefs.notes_known {
			if known && strings.has_prefix(key, prefix) {
				job.notes_known[strings.clone(key[len(prefix):])] = true
			}
		}
	}
	if id := ui.prefs.notes_group; id != "" && !job.notes_known[id] {
		job.notes_known[strings.clone(id)] = true
	}
	if job.account != nil && string(job.account) == ui.account_ref {
		for id, probe in ui.notes_probes {job.notes_probes[strings.clone(id)] = probe}
	}
	members, facts := folder_draft_reads(ui)
	job.read_members = members || folder_rules_need_members(ui.prefs)
	job.read_facts = facts + folder_async_facts(ui.prefs)
}

@(private)
chat_list_read :: proc(job: ^Chat_List_Work) {
	started := time.tick_now()
	defer local_timing_end(.chat_list_load, started)
	if marmot.presented_chat_list(job.client, job.account, true, &job.rows) != .OK {
		job.err = marmot.last_error()
		job.failed_members = job.read_members
		return
	}
	if job.read_members {
		job.failed_members = chat_members_fetch(job.client, job.account, job.rows, &job.members)
	}
	chat_identity_members_fetch(job.client, job.account, job.rows, &job.members)
	job.notes_rows, job.notes_complete = notes_find(job, job.rows)
	for fact in Folder_Async_Fact {
		if fact not_in job.read_facts {continue}
		list: ^marmot.String_List
		status: marmot.Status
		switch fact {
		case .Mention:
			status = marmot.folder_unread_mentions(job.client, job.account, &list)
		case .Pending:
			status = marmot.folder_pending_sends(job.client, job.account, &list)
		}
		if status != .OK {
			job.failed_facts += {fact}
			err := marmot.last_error()
			fmt.eprintfln("folder facts: %v: %s", fact, err)
			delete(err)
			continue
		}
		for id in list.items[:list.len] {
			key := string(id)
			if facts, ok := &job.folder_facts[key]; ok {
				facts^ += {fact}
			} else {
				job.folder_facts[strings.clone(key)] = {fact}
			}
		}
		marmot.string_list_free(list)
	}
	for i in 0 ..< job.rows.rows_len {
		row := &job.rows.rows[i].row
		if row.archived && !job.include_archived && string(row.group_id_hex) != job.open_archive {
			in_notes := false
			for note in job.notes_rows {if note == row {in_notes = true; break}}
			if !in_notes {continue}
		}
		chat_prepare_preview(job, job.client, string(job.account), row)
	}
}

@(private)
chat_prepare_preview :: proc(
	job: ^Chat_List_Work,
	client: ^marmot.Client,
	account: string,
	row: ^marmot.Chat_List_Row,
) {
	last := row.last_message
	// System summaries resolve profile labels through UI-owned caches.
	if last == nil ||
	   (last.group_system != nil &&
			   record_class(last.kind, string(last.plaintext)) == .System) {return}
	// An empty prepared preview also keeps the UI from repeating a read.
	preview, system_page := chat_row_preview(client, row, account, job.blocked, mode = .Worker)
	if system_page != nil {
		job.previews[string(row.group_id_hex)] = system_page
	} else {
		preview.text = strings.clone(preview.text)
		job.reading_previews[string(row.group_id_hex)] = preview
	}
}

@(private)
chat_list_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	defer free_all(context.temp_allocator)
	chat_list_read((^Chat_List_Work)(t.data))
}

// group_members reads the local roster. Resolve legacy UNKNOWN conversations
// here (and in archive/search loaders), never by doing I/O from UI helpers.
@(private)
chat_identity_members_fetch :: proc(
	client: ^marmot.Client,
	account: cstring,
	rows: ^marmot.Presented_Chat_List,
	members: ^map[string][]string,
) {
	if rows == nil {return}
	for i in 0 ..< rows.rows_len {
		chat_identity_member_fetch(client, account, &rows.rows[i], members)
	}
}

@(private)
chat_identity_member_fetch :: proc(
	client: ^marmot.Client,
	account: cstring,
	presented: ^marmot.Presented_Chat_Row,
	members: ^map[string][]string,
) {
	row := &presented.row
	group := string(row.group_id_hex)
	if group in members^ {return} 	// reuse folder-rule roster reads
	if !(row.conversation_kind == .UNKNOWN && chat_name_is_unnamed(string(row.group_name))) &&
	   !(row.conversation_kind == .DIRECT &&
			   !row.pending_confirmation &&
			   string(presented.presentation.peer_id) == "") {return}
	list: ^marmot.Group_Member_Record_List
	if marmot.group_members(client, account, row.group_id_hex, &list) != .OK ||
	   list == nil {return}
	ids := make([]string, list.len)
	for member, j in list.items[:list.len] {ids[j] = strings.clone(string(member.member_id_hex))}
	marmot.app_group_member_record_list_free(list)
	members^[strings.clone(group)] = ids
}

@(private)
chat_list_free :: proc(job: ^Chat_List_Work) {
	if job.worker != nil {thread.join(job.worker); thread.destroy(job.worker)}
	for _, page in job.previews {if page != nil {marmot.timeline_page_free(page)}}
	delete(job.previews)
	for _, preview in job.reading_previews {delete(preview.text)}
	delete(job.reading_previews)
	for hex in job.blocked {delete(hex)}
	delete(job.blocked)
	for id in job.notes_known {delete(id)}
	delete(job.notes_known)
	notes_probes_free(&job.notes_probes)
	delete(job.notes_rows)
	delete(job.notes_shared)
	chat_members_free(&job.members)
	for id in job.folder_facts {delete(id)}
	delete(job.folder_facts)
	if job.rows != nil {marmot.presented_chat_list_free(job.rows)}
	delete(job.account); delete(job.err); delete(job.open_archive)
}
