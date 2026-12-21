package main

import marmot "../marmot"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "nendo"

@(private)
Search_Kind :: enum {
	Global,
	Sidebar,
	Mentions,
}
@(private)
Search_Catalog :: struct {
	profiles:    map[string]Profile_Info, // keys borrow the roster
	ready, only: bool,
}

@(private)
Search_Job :: struct {
	worker:         ^thread.Thread,
	client:         ^marmot.Client,
	kind:           Search_Kind,
	account, input: string,
	group, sender:  string,
	since, until:   u64,
	attachment:     u32,
	cursor_at:      u64,
	cursor_id:      string,
	cursor_group:   string,
	append_page:    bool,
	more:           bool,
	next_at:        u64,
	next_id:        string,
	next_group:     string,
	groups:         [dynamic]string,
	hidden:         map[string]bool,
	revision:       u64,
	cancel:         bool, // atomic; stop obsolete work between store reads
	hits:           [dynamic]Gs_Hit,
	pages:          [dynamic]^marmot.Timeline_Page, // retained while a system hit borrows its event
	chats:          ^marmot.Presented_Chat_List,
	members:        map[string][]string, // current rosters for legacy conversation classification
	read_chats:     bool,
	catalog:        Search_Catalog,
	err:            string,
	ready:          bool,
}
@(private)
search_active: [Search_Kind]^Search_Job
@(private)
search_pending: [Search_Kind]^Search_Job
@(private)
search_revision: u64

@(private)
gs_catalog_stale :: proc(ui: ^Ui_State) -> bool {
	revision, loaded := ui.gs_catalog_revision.?
	return ui.gs_account != ui.account_ref || !loaded || revision != search_revision
}

@(private)
search_free :: proc(job: ^Search_Job) {
	if job == nil {return}
	for group in job.groups {delete(group)}
	delete(job.groups)
	for id in job.hidden {delete(id)}
	delete(job.hidden)
	for hit in job.hits {gs_free_hit(hit)}
	delete(job.hits)
	for page in job.pages {marmot.timeline_page_free(page)}
	delete(job.pages)
	if job.chats != nil {marmot.presented_chat_list_free(job.chats)}
	for _, info in job.catalog.profiles {profile_info_free(info)}
	delete(job.catalog.profiles)
	chat_members_free(&job.members)
	delete(job.account); delete(job.input); delete(job.err)
	delete(job.group); delete(job.sender); delete(job.cursor_id); delete(job.next_id)
	delete(job.cursor_group); delete(job.next_group)
	free(job)
}

// One active job and one replacement per surface. Typing never starts an
// unbounded set of threads, and replacing a queued query discards it outright.
@(private)
search_request :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	kind: Search_Kind,
	catalog_only := false,
) {
	if kind == .Global {gs_check_account(ui)}
	input :=
		kind == .Mentions ? "" : kind == .Global ? string(ui.gs_input[:]) : string(ui.sidebar_filter[:])
	since, until: u64
	if kind == .Global && !catalog_only {
		valid: bool
		since, until, valid = gs_dates(ui)
		if !valid {
			if active := search_active[kind];
			   active != nil {sync.atomic_store(&active.cancel, true)}
			search_free(search_pending[kind]); search_pending[kind] = nil
			ui.gs_loading = false
			return
		}
	}
	for job in ([]^Search_Job{search_pending[kind], search_active[kind]}) {
		if job != nil &&
		   !sync.atomic_load(&job.cancel) &&
		   job.account == ui.account_ref &&
		   job.revision == search_revision &&
		   (kind == .Sidebar || job.worker != nil || job == search_pending[kind]) {
			if catalog_only {
				if !job.catalog.only {continue}
			} else if job.catalog.only ||
			   job.input != input ||
			   (kind == .Global && !search_filters_match(job, ui, since, until)) {continue}
			if kind == .Global {ui.gs_loading = true}
			if job.worker == nil {job.ready = true}
			return
		}
	}
	active, pending := search_active[kind], search_pending[kind]
	if active != nil {sync.atomic_store(&active.cancel, true)}
	search_free(pending)
	search_pending[kind] = nil
	if client == nil || (kind == .Sidebar && strings.trim_space(input) == "") {
		if kind == .Global {ui.gs_loading = false}
		return
	}
	job := new(Search_Job)
	job.client, job.kind, job.revision = client, kind, search_revision
	job.account = strings.clone(ui.account_ref)
	if catalog_only {
		job.catalog.only, job.read_chats = true, true
		ui.gs_loading = true
		search_pending[kind] = job
		return
	}
	job.input = strings.clone(input)
	if kind == .Global {
		job.group, job.sender = strings.clone(ui.gs_group), strings.clone(ui.gs_sender)
		if notes_have_group(ui, job.group) && len(ui.notes_groups) > 1 {
			for group in ui.notes_groups {append(&job.groups, strings.clone(group))}
		}
		job.since, job.until, job.attachment = since, until, ui.gs_attachment
		job.append_page = ui.gs_append
		job.cursor_at, job.cursor_id = ui.gs_cursor_at, strings.clone(ui.gs_cursor_id)
		job.cursor_group = strings.clone(ui.gs_cursor_group)
		job.read_chats = gs_catalog_stale(ui)
		ui.gs_loading = true
	}
	for chat in ui.chats {
		if kind == .Global {break}
		if kind != .Sidebar && chat.pending {continue}
		append(&job.groups, strings.clone(chat.group_id))
	}
	if kind != .Global && ui.notes_primary != "" {
		for group in ui.notes_groups {
			if group != ui.notes_primary {append(&job.groups, strings.clone(group))}
		}
	}
	for id, hidden in ui.hidden {
		if hidden {job.hidden[strings.clone(id)] = true}
	}
	search_pending[kind] = job
}

@(private)
search_filters_match :: proc(job: ^Search_Job, ui: ^Ui_State, since, until: u64) -> bool {
	return(
		job.group == ui.gs_group &&
		job.sender == ui.gs_sender &&
		job.since == since &&
		job.until == until &&
		job.attachment == ui.gs_attachment &&
		job.append_page == ui.gs_append &&
		(!job.append_page ||
				(job.cursor_at == ui.gs_cursor_at &&
						job.cursor_id == ui.gs_cursor_id &&
						job.cursor_group == ui.gs_cursor_group)) \
	)
}

@(private)
search_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	job := (^Search_Job)(t.data)
	timing_start := time.tick_now()
	defer {if job.kind !=
		   .Mentions {local_timing_end(job.kind == .Global ? .message_search : .conversation_search, timing_start)}}
	defer frame_wake()
	defer free_all(context.temp_allocator)
	account := strings.clone_to_cstring(job.account, context.temp_allocator)
	if job.kind == .Global {
		search_global_page(job, account)
		return
	}
	for group in job.groups {
		if sync.atomic_load(&job.cancel) {return}
		query := marmot.Timeline_Message_Query {
			group_id_hex = strings.clone_to_cstring(group, context.temp_allocator),
			has_limit    = true,
			limit        = job.kind == .Mentions ? MI_FETCH_LIMIT : SIDEBAR_PAGE,
		}
		if job.kind == .Sidebar {
			query.search = strings.clone_to_cstring(job.input, context.temp_allocator)
			if !search_sidebar_chat(job, account, &query, group) {return}
			continue
		}
		page: ^marmot.Timeline_Page
		if marmot.timeline_messages(job.client, account, &query, &page) != .OK {
			job.err = marmot.last_error()
			return
		}
		search_mentions_page(job, group, page)
		marmot.timeline_page_free(page)
	}
	slice.sort_by(job.hits[:], proc(a, b: Gs_Hit) -> bool {
		return a.when_at == b.when_at ? a.msg_id > b.msg_id : a.when_at > b.when_at
	})
	for len(job.hits) > MI_HITS_MAX {gs_free_hit(pop(&job.hits))}
}

// Sidebar matches read per chat, newest first.
@(private = "file")
SIDEBAR_PAGE :: 16

// Marmot matches the stored source, so a chat's newest match can be
// markup, a link target or a system event's JSON. Page through its
// matches until one shows the text, or none remain. A system hit is only
// a candidate until search_drain phrases it, so the scan goes on past it
// to the next message. false: cancelled or failed.
@(private = "file")
search_sidebar_chat :: proc(
	job: ^Search_Job,
	account: cstring,
	query: ^marmot.Timeline_Message_Query,
	group: string,
) -> bool {
	for {
		if sync.atomic_load(&job.cancel) {return false}
		page: ^marmot.Timeline_Page
		if marmot.timeline_messages(job.client, account, query, &page) != .OK {
			job.err = marmot.last_error()
			return false
		}
		found, pending := false, false
		for i := int(page.messages_len) - 1; i >= 0 && !found; i -= 1 {
			hit := search_hit(job, group, &page.messages[i]) or_continue
			append(&job.hits, hit)
			pending ||= hit.system != nil
			found = hit.system == nil
		}
		more := page.has_more_before && page.messages_len > 0
		if more {
			oldest := &page.messages[0]
			query.has_before = true
			query.before = oldest.timeline_at
			query.before_message_id = strings.clone_to_cstring(
				string(oldest.message_id_hex),
				context.temp_allocator,
			)
		}
		if pending {append(&job.pages, page)} else {marmot.timeline_page_free(page)}
		if found || !more {return true}
	}
}

// One record as a search hit, matched against the text the timeline shows
// rather than the stored source Marmot's LIKE matched: markup, link
// targets and hidden payloads do not count. A system sentence
// needs UI-owned profile labels, so its hit borrows the event until
// search_phrase runs on the UI thread.
@(private)
search_hit :: proc(
	job: ^Search_Job,
	group: string,
	record: ^marmot.Timeline_Message_Record,
) -> (
	hit: Gs_Hit,
	ok: bool,
) {
	id := string(record.message_id_hex)
	if record.deleted || id == "" || message_hidden(job.hidden, group, id) {return}
	plaintext := string(record.plaintext)
	switch timeline_record_class(record, plaintext) {
	case .System:
		if record.group_system == nil {return}
		hit.system = record.group_system
	case .Message, .Agent_Item:
		text := reading_text(job.client, plaintext)
		// An attachment without a caption reads as its file name.
		for &outcome in record.media[:record.media_len] {
			if text != "" || outcome.tag != .ACCEPTED {continue}
			text = string(outcome.body.accepted.reference.display_name)
			if text == "" {text = tr("Attachment")}
		}
		at := 0
		if job.input != "" {
			at, _ = search_text_match(text, job.input, 0)
			if at < 0 {return}
		}
		hit.snippet = gs_snippet(text, utf8.rune_count(text[:at]))
	case .Theme, .Webxdc, .Hidden, .Modifier, .Unsupported:
		return
	}
	hit.group = strings.clone(group)
	hit.msg_id = strings.clone(id)
	mine := message_is_mine(record.direction, record.sender, job.account)
	hit.sender = strings.clone(mine ? "you" : string(record.sender))
	hit.when_at = record.timeline_at
	return hit, true
}

// Phrase the system hits search_hit left pending, with the UI's profile
// labels, and keep each only if its sentence matches.
@(private)
search_phrase :: proc(job: ^Search_Job, client: ^marmot.Client) {
	kept := 0
	for &hit in job.hits {
		if hit.system != nil {
			text := system_text(client, hit.system)
			hit.system = nil
			at := 0
			if job.input != "" {at, _ = search_text_match(text, job.input, 0)}
			if at < 0 {
				gs_free_hit(hit)
				continue
			}
			hit.snippet = gs_snippet(text, utf8.rune_count(text[:at]))
		}
		job.hits[kept] = hit
		kept += 1
	}
	resize(&job.hits, kept)
}

// Mentions are messages only. The raw check skips parsing for the many
// records without a mention token; the mention must then survive into the
// text the timeline shows, so one inside a link target does not count.
@(private)
search_mentions_page :: proc(job: ^Search_Job, group: string, page: ^marmot.Timeline_Page) {
	for i := int(page.messages_len) - 1; i >= 0; i -= 1 {
		if sync.atomic_load(&job.cancel) {return}
		record := &page.messages[i]
		id := string(record.message_id_hex)
		raw := string(record.plaintext)
		if record.deleted ||
		   id == "" ||
		   message_hidden(job.hidden, group, id) ||
		   message_is_mine(record.direction, record.sender, job.account) ||
		   record_class(record.kind, raw) != .Message ||
		   !text_mentions_me(raw, job.account) {continue}
		text := reading_text(job.client, raw)
		if !text_mentions_me(text, job.account) {continue}
		append(
			&job.hits,
			Gs_Hit {
				group = strings.clone(group),
				msg_id = strings.clone(id),
				sender = strings.clone(string(record.sender)),
				snippet = gs_snippet(text, 0),
				when_at = record.timeline_at,
			},
		)
	}
}

// A store page is bounded before crossing the FFI. Advance over unlisted rows
// too, otherwise a page of only hidden or markup matches would loop forever.
@(private)
search_global_page :: proc(job: ^Search_Job, account: cstring) {
	if sync.atomic_load(&job.cancel) {return}
	if job.read_chats {
		if marmot.presented_chat_list(job.client, account, true, &job.chats) != .OK {
			job.err = marmot.last_error()
			return
		}
		chat_identity_members_fetch(job.client, account, job.chats, &job.members)
		// Sender choices cover every local chat, not just the open roster.
		for i in 0 ..< job.chats.rows_len {
			if sync.atomic_load(&job.cancel) {return}
			row := &job.chats.rows[i].row
			group := string(row.group_id_hex)
			if group in job.members {continue}
			list: ^marmot.Group_Member_Record_List
			if marmot.group_members(job.client, account, row.group_id_hex, &list) != .OK ||
			   list == nil {continue}
			ids := make([]string, list.len)
			for member, j in list.items[:list.len] {ids[j] = strings.clone(string(member.member_id_hex))}
			marmot.app_group_member_record_list_free(list)
			job.members[strings.clone(group)] = ids
		}
		own, _ := read_profile(job.client, job.account, name_only = true)
		job.catalog.profiles[job.account] = own
		for _, ids in job.members {
			for id in ids {
				if sync.atomic_load(&job.cancel) {return}
				if id in job.catalog.profiles {continue}
				info, _ := read_profile(job.client, id, name_only = true)
				job.catalog.profiles[id] = info
			}
		}
		job.catalog.ready = true
	}
	if job.catalog.only ||
	   (job.input == "" &&
			   job.group == "" &&
			   job.sender == "" &&
			   job.since == 0 &&
			   job.until == 0 &&
			   job.attachment == 0) {return}
	query := marmot.Timeline_Message_Query {
		search            = strings.clone_to_cstring(job.input, context.temp_allocator),
		has_limit         = true,
		limit             = GS_HITS_MAX,
		has_since         = job.since != 0,
		since             = job.since,
		has_until         = job.until != 0,
		until             = job.until,
		attachment_type   = marmot.Timeline_Attachment_Type(job.attachment),
		search_wall_clock = true,
	}
	if job.group !=
	   "" {query.group_id_hex = strings.clone_to_cstring(job.group, context.temp_allocator)}
	if job.sender !=
	   "" {query.sender = strings.clone_to_cstring(job.sender, context.temp_allocator)}
	if job.append_page && job.cursor_id != "" {
		query.has_before = true
		query.before = job.cursor_at
		query.before_message_id = strings.clone_to_cstring(job.cursor_id, context.temp_allocator)
		query.cursor_group_id = strings.clone_to_cstring(job.cursor_group, context.temp_allocator)
	}
	groups := make([]cstring, len(job.groups), context.temp_allocator)
	for id, i in job.groups {groups[i] = strings.clone_to_cstring(id, context.temp_allocator)}
	pages := make([]^marmot.Timeline_Page, max(1, len(groups)), context.temp_allocator)
	for {
		if sync.atomic_load(&job.cancel) {return}
		query.limit = u32(GS_HITS_MAX - len(job.hits))
		for &page, i in pages {
			page = nil
			group_query := query
			scratch: [66]u8
			if len(groups) > 0 {group_query = notes_timeline_query(query, groups[i], &scratch)}
			if marmot.timeline_messages(job.client, account, &group_query, &page) != .OK {
				job.err = marmot.last_error()
				for loaded in pages[:i + 1] {if loaded != nil {marmot.timeline_page_free(loaded)}}
				return
			}
		}
		head := pages[0]
		records: []^marmot.Timeline_Message_Record
		count := int(head.messages_len)
		job.more = head.has_more_before && count > 0
		if len(groups) > 0 {
			records, job.more = notes_timeline_merge(pages, .None, int(query.limit))
			count = len(records)
		}
		if count > 0 {
			oldest := len(groups) > 0 ? records[0] : &head.messages[0]
			job.next_at = oldest.timeline_at
			delete(job.next_id)
			job.next_id = strings.clone(string(oldest.message_id_hex))
			delete(job.next_group)
			job.next_group = strings.clone(string(oldest.group_id_hex))
		}
		pending := false
		for i := count - 1; i >= 0; i -= 1 {
			record := len(groups) > 0 ? records[i] : &head.messages[i]
			hit := search_hit(job, string(record.group_id_hex), record) or_continue
			append(&job.hits, hit)
			pending ||= hit.system != nil
		}
		for page in pages {
			if pending {append(&job.pages, page)} else {marmot.timeline_page_free(page)}
		}
		if !job.more || len(job.hits) == GS_HITS_MAX {return}
		query.has_before = true
		query.before = job.next_at
		query.before_message_id = strings.clone_to_cstring(job.next_id, context.temp_allocator)
		query.cursor_group_id = strings.clone_to_cstring(job.next_group, context.temp_allocator)
	}
}

@(private)
search_current :: proc(job: ^Search_Job, ui: ^Ui_State) -> bool {
	input :=
		job.kind == .Mentions ? "" : job.kind == .Global ? string(ui.gs_input[:]) : string(ui.sidebar_filter[:])
	if job.kind == .Global {
		if job.catalog.only {return false}
		since, until, valid := gs_dates(ui)
		if !valid ||
		   ui.gs_error != "" ||
		   !search_filters_match(job, ui, since, until) {return false}
	}
	return(
		!sync.atomic_load(&job.cancel) &&
		job.account == ui.account_ref &&
		job.input == input &&
		(job.kind == .Mentions || job.revision == search_revision) &&
		(job.kind != .Global || ui.gs_open) \
	)
}

@(private)
search_drain :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	for kind in Search_Kind {
		job := search_active[kind]
		if job != nil && kind == .Global && !ui.gs_open {sync.atomic_store(&job.cancel, true)}
		if search_pending[kind] == nil {
			obsolete :=
				job != nil &&
				(job.account != ui.account_ref ||
						(kind != .Mentions && job.revision != search_revision))
			if kind == .Global {
				if ui.gs_open && (obsolete || (job == nil && gs_catalog_stale(ui))) {
					gs_refresh(ui, client)
				}
			} else if obsolete {
				search_request(ui, client, kind)
			}
		}
		if job != nil && job.worker != nil && thread.is_done(job.worker) {
			thread.join(job.worker); thread.destroy(job.worker)
			job.worker = nil
			job.ready = true
		}
		if job != nil && job.worker == nil && job.ready {
			job.ready = false
			catalog_current :=
				kind == .Global &&
				ui.gs_open &&
				job.account == ui.account_ref &&
				job.revision == search_revision &&
				!sync.atomic_load(&job.cancel)
			if catalog_current && job.catalog.only {
				ui.gs_loading = false
				if job.err != "" && ui.gs_error == "" {
					ui.gs_error = strings.clone(
						tr("Couldn't load chats and senders. Please try again."),
					)
				}
			}
			if catalog_current && job.catalog.ready {
				job.catalog.ready = false
				for id, info in job.catalog.profiles {
					profile_info(client, id)
					profile_adopt_name(ui, id, info.name, info.name_at)
					gs_add_sender(ui, id)
				}
				delete(job.catalog.profiles); job.catalog.profiles = nil
				fresh := make([dynamic]Chat_Row_Ui, 0, int(job.chats.rows_len))
				for &row in job.chats.rows[:job.chats.rows_len] {
					group := string(row.row.group_id_hex)
					if notes_destination(ui, group) != group {continue}
					append(&fresh, row_to_ui(client, &row, ui.account_ref, members = job.members))
				}
				chats_replace(&ui.gs_chats, fresh)
				ui.gs_catalog_revision = job.revision
				if gs_recheck_sender(ui, client) {continue}
			}
			if search_current(job, ui) {
				if job.err != "" {
					if kind == .Global {
						ui.gs_loading = false
						delete(ui.gs_error); ui.gs_error = strings.clone(job.err)
					}
					set_status(
						ui,
						fmt.aprintf(
							"%s %s",
							tr("Couldn't search messages. Please try again."),
							job.err,
						),
						.Error,
					)
				} else {
					search_phrase(job, client)
					indices := make(map[string]int, context.temp_allocator)
					for chat, i in ui.chats {indices[chat.group_id] = i}
					titles := make(map[string]string, context.temp_allocator)
					if kind != .Sidebar {
						if kind == .Global {
							if !job.append_page {gs_clear_hits(ui)}
							for chat in ui.gs_chats {titles[chat.group_id] = chat.title}
							ui.gs_loading, ui.gs_more = false, job.more
							ui.gs_cursor_at = job.next_at
							delete(ui.gs_cursor_id); ui.gs_cursor_id = strings.clone(job.next_id)
							delete(
								ui.gs_cursor_group,
							); ui.gs_cursor_group = strings.clone(job.next_group)
						} else {mi_clear(ui)}
						for &hit in job.hits {
							// Mentions by someone you blocked never reach the bell.
							if kind == .Mentions &&
							   (message_hidden(ui.hidden, hit.group, hit.msg_id) ||
									   ui.blocked[hit.sender]) {continue}
							group := notes_destination(ui, hit.group)
							i, ok := indices[group]
							if kind == .Global || ok {
								hit.chat = ok ? i : -1
								title := ok ? ui.chats[i].title : short_hex(group)
								if stored_title, found := titles[group];
								   found {title = stored_title}
								hit.title = strings.clone(title)
								if kind == .Global {gs_add_sender(ui, hit.sender)}
								label :=
									hit.sender == "you" ? "you" : profile_label(client, hit.sender)
								name := strings.clone(label)
								delete(hit.sender); hit.sender = name
								hit.at = format_day_clock(hit.when_at)
								if kind == .Global {
									append(&ui.gs_hits, hit)
								} else {
									append(
										&ui.mi_hits,
										Mention_Hit {
											group = hit.group,
											msg_id = hit.msg_id,
											title = hit.title,
											sender = hit.sender,
											snippet = hit.snippet,
											at = hit.at,
											when_at = hit.when_at,
											unread = !mi_is_read(ui, hit.msg_id),
										},
									)
									if ui.mi_open {mi_mark_read(ui, hit.msg_id)}
								}
								hit = {}
							}
						}
						if kind ==
						   .Global {stagger_arm(nendo.id("GsList").id)} else if ui.mi_open {save_settings(ui)}
					} else {
						resize(&ui.filter_hits, len(ui.chats))
						for &hit in ui.filter_hits {hit = false}
						for text in ui.filter_previews {delete(text)}
						resize(&ui.filter_previews, len(ui.chats))
						for &text in ui.filter_previews {text = ""}
						// A chat's hits run newest first; the first one left after
						// phrasing is its match.
						for hit in job.hits {
							if i, ok := indices[notes_destination(ui, hit.group)];
							   ok && !ui.filter_hits[i] {
								ui.filter_hits[i] = true
								ui.filter_previews[i] = strings.clone(hit.snippet)
							}
						}
					}
				}
			}
		}
		if job != nil && job.worker != nil {continue}
		next := search_pending[kind]
		if next == nil {
			if job != nil &&
			   (kind == .Mentions ||
					   job.account != ui.account_ref ||
					   job.revision != search_revision ||
					   (kind == .Global && !ui.gs_open)) {
				search_free(job); search_active[kind] = nil
			}
			continue
		}
		search_pending[kind] = nil
		if next.account != ui.account_ref || (kind == .Global && !ui.gs_open) {
			search_free(next)
			continue
		}
		search_free(job)
		next.worker = thread.create(search_worker)
		next.worker.data = next
		search_active[kind] = next
		thread.start(next.worker)
	}
}

@(private)
search_stop :: proc() {
	for kind in Search_Kind {
		job := search_active[kind]
		if job != nil && job.worker != nil {
			sync.atomic_store(&job.cancel, true)
			thread.join(job.worker); thread.destroy(job.worker)
		}
		search_free(job); search_free(search_pending[kind])
		search_active[kind], search_pending[kind] = nil, nil
	}
}
