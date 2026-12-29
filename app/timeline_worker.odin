package main

import marmot "../marmot"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import rl "sdlrl"

@(private)
Timeline_Direction :: enum {
	None,
	Older,
	Newer,
}
@(private)
Timeline_Thread_Request :: struct {
	revision: u64,
	parent:   cstring, // owned by the mailbox, then by the worker
	group:    cstring, // borrowed from the job
}
@(private)
Timeline_Thread_Result :: struct {
	revision: u64,
	state:    Thread_Placement,
}
@(private = "file")
Timeline_Read :: struct {
	read_request:          cstring,
	read_request_revision: u64,
	read_latest:           string, // UI-thread deduplication
	read_row:              ^marmot.Chat_List_Row,
	read_result_revision:  u64,
	read_error:            string,
}

@(private)
Timeline_Work :: struct {
	mutex:                  sync.Mutex,
	worker:                 ^thread.Thread,
	client:                 ^marmot.Client,
	account, group, search: cstring, // immutable, owned until the worker joins
	sources:                []cstring, // owned native group IDs for merged Notes
	cancel:                 bool,
	request:                Timeline_Direction,
	page:                   ^marmot.Timeline_Page, // mailbox owns the latest complete snapshot
	err:                    string,
	paged:                  bool,
	at:                     time.Tick,
	using read:             Timeline_Read,
	source_reads:           []Timeline_Read,
	thread_request:         Timeline_Thread_Request,
	thread_result:          Timeline_Thread_Result,
	closed:                 bool,
}
@(private)
timeline_job: ^Timeline_Work
@(private)
timeline_retired: [dynamic]^Timeline_Work
@(private)
timeline_page: ^marmot.Timeline_Page // UI-owned; local actions can re-project it

// Keep only the latest unfiltered window. A search result or an older
// window cannot stand in for the first page when a chat opens.
@(private = "file")
TIMELINE_CACHE_MAX :: 4

@(private = "file")
timeline_cacheable :: proc(page: ^marmot.Timeline_Page) -> bool {
	if page.has_more_after || page.messages_len > TL_PAGE {return false}
	// Retention belongs to the runtime. Never replay a snapshot that
	// might bring back a disappearing message or quoted preview.
	for record in page.messages[:page.messages_len] {
		if record.has_retention_expires_at ||
		   (record.reply_preview != nil && record.reply_preview.has_retention_expires_at) ||
		   (record.body_quote_preview != nil &&
				   record.body_quote_preview.has_retention_expires_at) {
			return false
		}
	}
	return true
}

@(private = "file")
Timeline_Cached :: struct {
	account, group: string,
	page:           ^marmot.Timeline_Page,
}

@(private = "file")
timeline_cache: [dynamic]Timeline_Cached // least recently left first

@(private = "file")
timeline_cache_take :: proc(account, group: string) -> ^marmot.Timeline_Page {
	for entry, i in timeline_cache {
		if entry.account != account || entry.group != group {continue}
		delete(entry.account); delete(entry.group)
		ordered_remove(&timeline_cache, i)
		return entry.page
	}
	return nil
}

@(private = "file")
timeline_cache_put :: proc(account, group: string, page: ^marmot.Timeline_Page) {
	if stale := timeline_cache_take(account, group);
	   stale != nil {marmot.timeline_page_free(stale)}
	if len(timeline_cache) >= TIMELINE_CACHE_MAX {
		oldest := timeline_cache[0]
		delete(oldest.account); delete(oldest.group)
		marmot.timeline_page_free(oldest.page)
		ordered_remove(&timeline_cache, 0)
	}
	append(&timeline_cache, Timeline_Cached{strings.clone(account), strings.clone(group), page})
}

@(private)
timeline_cache_drop :: proc(account, group: string) {
	if page := timeline_cache_take(account, group); page != nil {marmot.timeline_page_free(page)}
}

@(private)
timeline_cache_clear :: proc() {
	for entry in timeline_cache {
		delete(entry.account); delete(entry.group)
		marmot.timeline_page_free(entry.page)
	}
	delete(timeline_cache)
	timeline_cache = {}
}

// Cached rows can scroll before the subscription is ready to page or mark read.
@(private)
timeline_rows_shown :: proc(ui: ^Ui_State) -> bool {
	return !ui.timeline_loading || (timeline_page != nil && len(ui.messages) > 0)
}

@(private)
timeline_chat_scope :: proc(ui: ^Ui_State, job: ^Timeline_Work) -> bool {
	return(
		job != nil &&
		ui.selected >= 0 &&
		ui.selected < len(ui.chats) &&
		string(job.account) == ui.account_ref &&
		string(job.group) == ui.chats[ui.selected].group_id \
	)
}

@(private)
timeline_group_scope :: proc(ui: ^Ui_State, job: ^Timeline_Work) -> bool {
	if !timeline_chat_scope(ui, job) {return false}
	sources := notes_sources(ui)
	if len(sources) < 2 {return len(job.sources) == 0}
	if len(sources) != len(job.sources) {return false}
	for source, i in sources {if source != string(job.sources[i]) {return false}}
	return true
}

@(private)
timeline_scope :: proc(ui: ^Ui_State, search: string) -> bool {
	return timeline_group_scope(ui, timeline_job) && string(timeline_job.search) == search
}

@(private)
thread_check_placement :: proc(ui: ^Ui_State) -> bool {
	ui.thread_placement_revision += 1
	ui.thread_placement = .Checking
	job := timeline_job
	if !timeline_group_scope(ui, job) {return false}
	sync.lock(&job.mutex)
	defer sync.unlock(&job.mutex)
	if job.closed {
		ui.thread_placement = .Error
		return false
	}
	parent := thread_cur(ui)
	native_group := cstring(nil)
	source := thread_source(ui)
	if parent == "" || source == string(job.group) {native_group = job.group}
	for candidate in job.sources {
		if string(candidate) == source {native_group = candidate; break}
	}
	if native_group == nil {
		ui.thread_placement = .Error
		return false
	}
	delete(job.thread_request.parent)
	job.thread_request = {
		revision = ui.thread_placement_revision,
		parent   = parent == "" ? nil : strings.clone_to_cstring(parent),
		group    = native_group,
	}
	return true
}

@(private)
timeline_check_thread :: proc(
	job: ^Timeline_Work,
	request: Timeline_Thread_Request,
) -> Thread_Placement {
	placement: ^marmot.Thread_Reply_Context
	status := marmot.thread_reply_context(
		job.client,
		job.account,
		request.group,
		request.parent,
		&placement,
	)
	defer marmot.thread_reply_context_free(placement)
	if status != .OK {
		detail := marmot.last_error()
		fmt.eprintfln("thread placement: %v %s", status, detail)
		delete(detail)
		return .Error
	}
	return placement != nil ? .Ready : .Unavailable
}

@(private = "file")
timeline_release_page :: proc(job: ^Timeline_Work, page: ^marmot.Timeline_Page) {
	if page == nil {return}
	if len(job.sources) > 0 {
		notes_timeline_page_free(page)
	} else {
		marmot.timeline_page_free(page)
	}
}

@(private = "file")
timeline_read_state :: proc(job: ^Timeline_Work, i: int) -> (cstring, ^Timeline_Read) {
	if len(job.sources) == 0 {return job.group, &job.read}
	return job.sources[i], &job.source_reads[i]
}

@(private = "file")
timeline_commit_reads :: proc(job: ^Timeline_Work) {
	for i in 0 ..< max(1, len(job.sources)) {
		group, read := timeline_read_state(job, i)
		sync.lock(&job.mutex)
		request, revision := read.read_request, read.read_request_revision
		read.read_request = nil
		sync.unlock(&job.mutex)
		if request == nil {continue}
		row: ^marmot.Chat_List_Row
		status := marmot.mark_timeline_message_read(job.client, job.account, group, request, &row)
		delete(request)
		err := status != .OK ? marmot.last_error() : ""
		sync.lock(&job.mutex)
		if row != nil {
			if read.read_row != nil {marmot.chat_list_row_free(read.read_row)}
			read.read_row, read.read_result_revision = row, revision
		}
		delete(read.read_error)
		read.read_error = err
		sync.unlock(&job.mutex)
		frame_wake()
	}
}

@(private)
timeline_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	job := (^Timeline_Work)(t.data)
	defer frame_wake()
	open_start := time.tick_now()
	sub: ^marmot.Timeline_Subscription
	status: marmot.Status
	page: ^marmot.Timeline_Page
	merged := len(job.sources) > 0
	notes := Notes_Timeline_Window {
		limit = TL_PAGE,
	}
	wake_subs := make([]^marmot.Timeline_Subscription, len(job.sources))
	wake_index := 0
	defer {
		if sub != nil {marmot.timeline_sub_free(sub)}
		for wake in wake_subs {if wake != nil {marmot.timeline_sub_free(wake)}}
		delete(wake_subs)
	}
	if merged {
		for group, i in job.sources {
			status = marmot.timeline_subscribe(
				job.client,
				job.account,
				group,
				true,
				1,
				&wake_subs[i],
			)
			if status != .OK {break}
		}
		if status == .OK {status = notes_timeline_refresh(job, &notes, .None, &page)}
	} else {
		status = marmot.timeline_subscribe(job.client, job.account, job.group, true, TL_PAGE, &sub)
		if status == .OK {status = marmot.timeline_snapshot(sub, &page)}
	}
	local_timing_end(.timeline_open, open_start)
	direction := Timeline_Direction.None
	placement: Timeline_Thread_Request
	defer delete(placement.parent)
	for {
		// A live update can affect placement even if none of its rows are in the window.
		refresh_placement := status == .OK && page != nil && direction == .None
		if !merged && status == .OK && page != nil && string(job.search) != "" {
			marmot.timeline_page_free(page)
			page = nil
			query := marmot.Timeline_Message_Query {
				group_id_hex = job.group,
				search       = job.search,
				has_limit    = true,
				limit        = TL_PAGE,
			}
			status = marmot.timeline_messages(job.client, job.account, &query, &page)
		}
		sync.lock(&job.mutex)
		cancel := job.cancel
		job.closed = cancel || (status != .OK && status != .TIMEOUT)
		if job.thread_request.revision != 0 {
			delete(placement.parent)
			placement = job.thread_request
			job.thread_request = {}
			refresh_placement = true
		}
		check_placement := refresh_placement && placement.parent != nil && !job.closed
		if check_placement {job.thread_result = {placement.revision, .Checking}}
		if status == .OK && page != nil {
			timeline_release_page(job, job.page)
			job.page = page
			page = nil
			job.at = time.tick_now()
		}
		job.paged ||= direction != .None
		if status != .OK && status != .TIMEOUT {
			delete(job.err)
			job.err = marmot.last_error()
			if job.err == "" {job.err = strings.clone(N_("Timeline subscription closed."))}
		}
		direction = job.request
		job.request = .None
		sync.unlock(&job.mutex)
		if status != .TIMEOUT || check_placement {frame_wake()}
		if check_placement {
			state := timeline_check_thread(job, placement)
			sync.lock(&job.mutex)
			job.thread_result = {placement.revision, state}
			sync.unlock(&job.mutex)
			frame_wake()
		}
		timeline_commit_reads(job)
		if cancel || (status != .OK && status != .TIMEOUT) {break}
		page_start := time.tick_now()
		if merged {
			if direction == .None {
				wake: ^marmot.Timeline_Page
				status = marmot.timeline_next(wake_subs[wake_index], 100, &wake)
				wake_index = (wake_index + 1) % len(wake_subs)
				if wake != nil {marmot.timeline_page_free(wake)}
			}
			if direction != .None || status == .OK {
				status = notes_timeline_refresh(job, &notes, direction, &page)
			}
		} else {
			switch direction {
			case .Older:
				status = marmot.timeline_back(sub, TL_PAGE, &page)
			case .Newer:
				status = marmot.timeline_forward(sub, TL_PAGE, &page)
			case .None:
				status = marmot.timeline_next(sub, 100, &page)
			}
		}
		if direction != .None {local_timing_end(.timeline_page, page_start)}
		free_all(context.temp_allocator)
	}
	timeline_release_page(job, page)
}

@(private)
timeline_retire :: proc(keep_page := false) {
	if timeline_job == nil {return}
	sync.lock(&timeline_job.mutex)
	timeline_job.cancel = true
	sync.unlock(&timeline_job.mutex)
	if timeline_page != nil {
		if keep_page &&
		   len(timeline_job.sources) == 0 &&
		   string(timeline_job.search) == "" &&
		   timeline_cacheable(timeline_page) {
			timeline_cache_put(
				string(timeline_job.account),
				string(timeline_job.group),
				timeline_page,
			)
		} else {
			timeline_release_page(timeline_job, timeline_page)
		}
	}
	timeline_page = nil
	append(&timeline_retired, timeline_job)
	timeline_job = nil
}

@(private)
timeline_clear_content :: proc(ui: ^Ui_State) {
	event_data_close(&ui.event_data)
	append(&retired_messages, ..ui.messages[:])
	clear(&ui.messages)
	ui.exhausted_pin = {}
	messages_rebind(ui)
	sel_clear(ui)
}

@(private)
timeline_start :: proc(client: ^marmot.Client, ui: ^Ui_State, search: string) {
	if !timeline_scope(ui, search) {clear_jump_unread(ui)}
	group := ui.chats[ui.selected].group_id
	sources := notes_sources(ui)
	scope_changed :=
		timeline_chat_scope(ui, timeline_job) && !timeline_group_scope(ui, timeline_job)
	timeline_retire(keep_page = !scope_changed)
	delete(ui.timeline_error); ui.timeline_error = ""
	if scope_changed || ui.messages_account != ui.account_ref || ui.messages_group != group {
		timeline_clear_content(ui)
	}
	ui.timeline_loading, ui.timeline_paging = true, false
	ui.tl_has_more, ui.tl_has_after = false, false
	if conversation_deleting(ui.account_ref, group) {return}
	job := new(Timeline_Work)
	job.client = client
	job.account = strings.clone_to_cstring(ui.account_ref)
	job.group = strings.clone_to_cstring(group)
	job.search = strings.clone_to_cstring(search)
	if len(sources) > 1 {
		timeline_cache_drop(ui.account_ref, group)
		job.sources = make([]cstring, len(sources))
		job.source_reads = make([]Timeline_Read, len(sources))
		for source, i in sources {job.sources[i] = strings.clone_to_cstring(source)}
	}
	job.worker = thread.create(timeline_worker)
	job.worker.data = job
	timeline_job = job
	if thread_cur(ui) != "" {thread_check_placement(ui)}
	thread.start(job.worker)
	if search == "" && len(job.sources) == 0 {
		if cached := timeline_cache_take(ui.account_ref, group); cached != nil {
			timeline_page = cached
			timeline_apply(client, ui, cached, cached = true)
		}
	}
}

@(private)
timeline_paginate :: proc(ui: ^Ui_State, direction: Timeline_Direction, preserve_anchor := false) {
	if timeline_job == nil || ui.timeline_loading || ui.timeline_paging {return}
	if !preserve_anchor {
		if len(ui.messages) > 0 {
			index := direction == .Older ? 0 : len(ui.messages) - 1
			msg := ui.messages[index]
			jump_set(ui, msg.id, msg.group)
		} else {
			jump_clear(ui)
		}
	}
	ui.timeline_paging = true
	sync.lock(&timeline_job.mutex)
	timeline_job.request = direction
	sync.unlock(&timeline_job.mutex)
}

@(private)
jump_clear :: proc(ui: ^Ui_State) {
	delete(ui.jump_id); delete(ui.jump_group)
	ui.jump_id, ui.jump_group = "", ""
}

@(private)
jump_set :: proc(ui: ^Ui_State, id, group: string) {
	jump_clear(ui)
	ui.jump_id, ui.jump_group = strings.clone(id), strings.clone(group)
}

@(private)
timeline_free :: proc(job: ^Timeline_Work) {
	thread.join(job.worker)
	thread.destroy(job.worker)
	timeline_release_page(job, job.page)
	delete(job.account); delete(job.group); delete(job.search); delete(job.err)
	for i in 0 ..< max(1, len(job.sources)) {
		_, read := timeline_read_state(job, i)
		delete(read.read_request); delete(read.read_latest); delete(read.read_error)
		if read.read_row != nil {marmot.chat_list_row_free(read.read_row)}
	}
	for source in job.sources {delete(source)}
	delete(job.sources); delete(job.source_reads)
	delete(job.thread_request.parent)
	free(job)
}

// Only mark messages in the applied latest window. The unread divider was
// captured before this request; neither a rail update nor its result moves it.
@(private)
timeline_mark_read :: proc(ui: ^Ui_State) {
	job := timeline_job
	if job == nil || !timeline_scope(ui, "") || ui.timeline_loading || ui.tl_has_after {return}
	chat := &ui.chats[ui.selected]
	readable: map[[2]string]bool
	if len(job.sources) > 0 {
		if timeline_page == nil {return}
		readable = make(map[[2]string]bool, context.temp_allocator)
		for msg in ui.messages {
			if msg.read_markable && (!msg.system || chat.group_read_activity) {
				readable[{msg.group, msg.id}] = true
			}
		}
	}
	queued := false
	for i in 0 ..< max(1, len(job.sources)) {
		group, read := timeline_read_state(job, i)
		id := ""
		if len(job.sources) > 0 {
			#reverse for &row in timeline_page.messages[:timeline_page.messages_len] {
				if string(row.group_id_hex) != string(group) ||
				   !timeline_record_markable(&row) {continue}
				if candidate := string(row.message_id_hex);
				   ([2]string{string(group), candidate}) in readable {
					id = candidate
					break
				}
			}
		} else {
			last := -1
			for &msg, index in ui.messages {
				if msg.read_markable &&
				   (!msg.system || chat.group_read_activity) &&
				   msg.id != "" &&
				   (last < 0 || msg.mls_order > ui.messages[last].mls_order) {last = index}
			}
			if last >= 0 {id = ui.messages[last].id}
		}
		if id == "" {continue}
		if id == read.read_latest {continue}
		delete(read.read_latest)
		read.read_latest = strings.clone(id)
		sync.lock(&job.mutex)
		delete(read.read_request)
		read.read_request = strings.clone_to_cstring(id)
		read.read_request_revision = chat_list_revision
		sync.unlock(&job.mutex)
		queued = true
	}
	if queued && chat.group_id in ui.prefs.unread_ids {
		delete_key(&ui.prefs.unread_ids, chat.group_id)
		ui.settings_dirty = true
	}
}

@(private)
timeline_read_apply :: proc(
	ui: ^Ui_State,
	row: ^marmot.Chat_List_Row,
	chat: ^Chat_Row_Ui,
	revision: u64,
) {
	if revision != chat_list_revision {
		// The write may have committed after the revision changed. Refresh
		// from storage without copying a row that could predate the current cursor.
		chat_list_request(ui)
		return
	}
	chat_read_apply(ui, row, chat)
}

@(private)
timeline_read_drain_job :: proc(ui: ^Ui_State, job: ^Timeline_Work, chat: ^Chat_Row_Ui) {
	if string(job.account) != ui.account_ref {return}
	for i in 0 ..< max(1, len(job.sources)) {
		group, read := timeline_read_state(job, i)
		sync.lock(&job.mutex)
		row, err, revision := read.read_row, read.read_error, read.read_result_revision
		read.read_row, read.read_error = nil, ""
		sync.unlock(&job.mutex)
		if row != nil {
			target := chat != nil && chat.group_id == string(group) ? chat : nil
			timeline_read_apply(ui, row, target, revision)
			marmot.chat_list_row_free(row)
		}
		if err != "" {
			if chat != nil {
				set_status(
					ui,
					fmt.aprintf(
						"%s %s",
						tr("Couldn't mark the chat read. Please try again."),
						err,
					),
					.Error,
				)
			}
			delete(err)
		}
	}
}

// Apply read commits before either Archive or live snapshots can replace the rows.
@(private)
timeline_drain_reads :: proc(ui: ^Ui_State) {
	for i := len(timeline_retired) - 1; i >= 0; i -= 1 {
		retired := timeline_retired[i]
		done := thread.is_done(retired.worker)
		timeline_read_drain_job(ui, retired, nil)
		if done {
			timeline_free(retired)
			unordered_remove(&timeline_retired, i)
		}
	}
	if job := timeline_job; job != nil {
		chat := timeline_group_scope(ui, job) ? &ui.chats[ui.selected] : nil
		timeline_read_drain_job(ui, job, chat)
	}
}

@(private)
timeline_drain :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.message_details.id != "" &&
	   (ui.page != .Chats || !timeline_group_matches(ui, ui.message_details.group)) {
		message_details_clear(ui)
	}
	if ui.event_data.id != "" &&
	   ui.event_data.source == .Timeline &&
	   (ui.selected < 0 || ui.page != .Chats) {
		event_data_close(&ui.event_data)
	}
	job := timeline_job
	if job == nil {return}
	if !timeline_scope(ui, string(job.search)) {
		timeline_retire()
		ui.timeline_loading, ui.timeline_paging = false, false
		return
	}
	sync.lock(&job.mutex)
	page, err, paged, at := job.page, job.err, job.paged, job.at
	job.page, job.err, job.paged = nil, "", false
	placement, closed := job.thread_result, job.closed
	job.thread_result = {}
	sync.unlock(&job.mutex)
	if thread_cur(ui) != "" {
		if closed {
			ui.thread_placement = .Error
		} else if placement.revision != 0 && placement.revision == ui.thread_placement_revision {
			ui.thread_placement = placement.state
		}
	}
	if err != "" {
		delete(ui.timeline_error)
		ui.timeline_error = fmt.aprintf(
			"%s %s",
			tr("Couldn't load messages. Please try again."),
			tr(err), // marmot's error text or the worker's N_ fallback
		)
		set_status(ui, strings.clone(ui.timeline_error), .Error)
		delete(err)
		ui.timeline_loading, ui.timeline_paging = false, false
	}
	if page == nil {return}
	local_timing_end(.timeline_handoff, at)
	initial := ui.timeline_loading
	// An explicit latest click must survive a page already in flight.
	latest := ui.scroll_pending && ui.jump_id == ""
	refreshing_cache := initial && timeline_page != nil
	timeline_release_page(job, timeline_page)
	timeline_page = page
	live_at := !initial && !paged && string(job.search) == "" ? at : time.Tick{}
	timeline_apply(client, ui, page, preserve_scroll = refreshing_cache, live_at = live_at)
	ui.timeline_loading = false
	if initial {edit_restore(ui)}
	if paged {
		ui.timeline_paging = false
		ui.scroll_pending = latest
	}
	if !page.has_more_after && (initial || rl.IsWindowFocused()) {
		timeline_mark_read(ui)
	}
}

@(private)
timeline_stop :: proc() {
	timeline_retire()
	timeline_cache_clear()
	for job in timeline_retired {timeline_free(job)}
	delete(timeline_retired)
	timeline_retired = {}
}
