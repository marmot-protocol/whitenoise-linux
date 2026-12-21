package main

import marmot "../marmot"

@(private = "file")
NOTES_WINDOW_LIMIT :: 200 // MDK caps a single cursor query at 200 rows.

@(private = "file")
Notes_Timeline_Cursor :: struct {
	at:    u64,
	id:    [65]u8,
	group: cstring, // borrowed from the job
}

@(private)
Notes_Timeline_Window :: struct {
	limit: int,
	first: Notes_Timeline_Cursor,
	upper: Notes_Timeline_Cursor, // nil group while the window follows the head
}

@(private = "file")
Notes_Timeline_Page :: struct {
	page:   marmot.Timeline_Page, // first field, returned to the caller
	native: [dynamic]^marmot.Timeline_Page,
}
#assert(offset_of(Notes_Timeline_Page, page) == 0)

@(private)
notes_timeline_page_free :: proc(page: ^marmot.Timeline_Page) {
	owned := (^Notes_Timeline_Page)(page)
	for native in owned.native {marmot.timeline_page_free(native)}
	delete(owned.native)
	delete(page.messages[:page.messages_len])
	free(owned)
}

@(private = "file")
notes_timeline_cursor :: proc(job: ^Timeline_Work, row: ^marmot.Timeline_Message_Record) -> Notes_Timeline_Cursor {
	cursor := Notes_Timeline_Cursor{at = row.timeline_at}
	copy(cursor.id[:], transmute([]u8)string(row.message_id_hex))
	for group in job.sources {
		if string(group) == string(row.group_id_hex) {cursor.group = group; break}
	}
	return cursor
}

// Native group cursors omit group ID and require a 32-byte hex ID. Move one
// hex ID past the cursor to include the equal ID from this source.
@(private)
notes_timeline_query :: proc(
	base: marmot.Timeline_Message_Query,
	group: cstring,
	scratch: ^[66]u8,
	inclusive := false,
) -> marmot.Timeline_Message_Query {
	query := base
	query.group_id_hex = group
	query.search_wall_clock = true
	query.cursor_group_id = nil
	group_id, cursor_group := string(group), string(base.cursor_group_id)
	before := base.has_before && (group_id < cursor_group || (inclusive && group_id == cursor_group))
	after := base.has_after && (group_id > cursor_group || (inclusive && group_id == cursor_group))
	if !before && !after {return query}
	id := before ? string(base.before_message_id) : string(base.after_message_id)
	copy(scratch[:], transmute([]u8)id)
	scratch[len(id)] = 0
	hex := "0123456789abcdef"
	step := before ? 1 : -1
	carry := true
	for i := len(id) - 1; i >= 0; i -= 1 {
		b := scratch[i]
		digit := b <= '9' ? int(b - '0') : int(b - 'a') + 10
		digit += step
		scratch[i] = hex[(digit + 16) % 16]
		if digit >= 0 && digit < 16 {carry = false; break}
	}
	if before {
		query.before_message_id = cstring(raw_data(scratch[:]))
		if carry {query.before += 1}
	} else {
		query.after_message_id = cstring(raw_data(scratch[:]))
		if carry {query.after -= 1}
	}
	return query
}

@(private = "file")
notes_timeline_before :: proc(a, b: ^marmot.Timeline_Message_Record) -> bool {
	if a.timeline_at != b.timeline_at {return a.timeline_at < b.timeline_at}
	a_id, b_id := string(a.message_id_hex), string(b.message_id_hex)
	if a_id != b_id {return a_id < b_id}
	return string(a.group_id_hex) < string(b.group_id_hex)
}

// Each source is already ascending. Walk the requested edge and copy only
// pointers to the records that fit in the merged page.
@(private)
notes_timeline_merge :: proc(
	pages: []^marmot.Timeline_Page,
	direction: Timeline_Direction,
	limit: int,
) -> ([]^marmot.Timeline_Message_Record, bool) {
	forward := direction == .Newer
	more := false
	total := 0
	for page in pages {
		total += int(page.messages_len)
		more ||= forward ? page.has_more_after : page.has_more_before
	}
	count := min(limit, total)
	if count == 0 {return nil, more || total > limit}
	out := make([]^marmot.Timeline_Message_Record, count, context.temp_allocator)
	used := make([]int, len(pages), context.temp_allocator)
	for i in 0 ..< len(out) {
		best: ^marmot.Timeline_Message_Record
		source := -1
		for page, j in pages {
			n := int(page.messages_len)
			if used[j] == n {continue}
			row := &page.messages[forward ? used[j] : n - 1 - used[j]]
			if best == nil || (forward ? notes_timeline_before(row, best) : notes_timeline_before(best, row)) {
				best, source = row, j
			}
		}
		out[forward ? i : len(out) - 1 - i] = best
		used[source] += 1
	}
	return out, more || total > limit
}

@(private = "file")
notes_timeline_range :: proc(
	job: ^Timeline_Work,
	edge: Timeline_Direction,
	cursor: ^Notes_Timeline_Cursor,
	limit: int,
) -> marmot.Timeline_Message_Query {
	query := marmot.Timeline_Message_Query{search = job.search, has_limit = true, limit = u32(limit)}
	if edge != .None {
		query.cursor_group_id = cursor.group
		if edge == .Older {
			query.has_before, query.before, query.before_message_id = true, cursor.at, cstring(raw_data(cursor.id[:]))
		} else {
			query.has_after, query.after, query.after_message_id = true, cursor.at, cstring(raw_data(cursor.id[:]))
		}
	}
	return query
}

@(private = "file")
notes_timeline_fetch :: proc(
	job: ^Timeline_Work,
	owned: ^Notes_Timeline_Page,
	edge: Timeline_Direction,
	cursor: ^Notes_Timeline_Cursor,
	limit: int,
	inclusive := false,
) -> ([]^marmot.Timeline_Message_Record, bool, marmot.Status) {
	base := notes_timeline_range(job, edge, cursor, limit)
	start := len(owned.native)
	for group in job.sources {
		scratch: [66]u8
		query := notes_timeline_query(base, group, &scratch, inclusive)
		page: ^marmot.Timeline_Page
		status := marmot.timeline_messages(job.client, job.account, &query, &page)
		if status != .OK {return nil, false, status}
		append(&owned.native, page)
	}
	rows, more := notes_timeline_merge(owned.native[start:], edge, limit)
	return rows, more, .OK
}

@(private = "file")
notes_timeline_more :: proc(
	job: ^Timeline_Work,
	edge: Timeline_Direction,
	cursor: ^Notes_Timeline_Cursor,
) -> (bool, marmot.Status) {
	// LIMIT 0 checks for an extra row without hydrating a message.
	base := notes_timeline_range(job, edge, cursor, 0)
	for group in job.sources {
		scratch: [66]u8
		query := notes_timeline_query(base, group, &scratch)
		page: ^marmot.Timeline_Page
		status := marmot.timeline_messages(job.client, job.account, &query, &page)
		if status != .OK {return false, status}
		more := edge == .Older ? page.has_more_before : page.has_more_after
		marmot.timeline_page_free(page)
		if more {return true, .OK}
	}
	return false, .OK
}

// Keep one global window, not a window per source. Re-read it on projection
// changes so edits, expiry and imported history come from native storage.
@(private)
notes_timeline_refresh :: proc(
	job: ^Timeline_Work,
	window: ^Notes_Timeline_Window,
	direction: Timeline_Direction,
	out: ^^marmot.Timeline_Page,
) -> marmot.Status {
	owned := new(Notes_Timeline_Page)
	defer if out^ != &owned.page {notes_timeline_page_free(&owned.page)}
	edge := Timeline_Direction.None
	cursor: ^Notes_Timeline_Cursor
	if window.upper.group != nil {
		edge, cursor = .Older, &window.upper
		if direction == .Newer {edge, cursor = .Newer, &window.first}
	}
	rows, more, status := notes_timeline_fetch(job, owned, edge, cursor, window.limit, inclusive = true)
	if status != .OK {return status}
	if len(rows) == 0 && edge != .None {
		// Retention can erase a detached window. Reopen at the head.
		edge = .None
		rows, more, status = notes_timeline_fetch(job, owned, edge, nil, window.limit)
		if status != .OK {return status}
	}
	before, after := edge != .Newer && more, edge == .Newer && more
	left, right := rows, ([]^marmot.Timeline_Message_Record)(nil)
	if direction == .Older && before {
		bound := notes_timeline_cursor(job, rows[0])
		left, before, status = notes_timeline_fetch(job, owned, .Older, &bound, TL_PAGE)
		right = rows
	} else if direction == .Newer && after {
		bound := notes_timeline_cursor(job, rows[len(rows) - 1])
		right, after, status = notes_timeline_fetch(job, owned, .Newer, &bound, TL_PAGE)
	}
	if status != .OK {return status}

	// Extend by one page and trim from the opposite edge, as native windows do.
	total := len(left) + len(right)
	lo, hi := 0, total
	if total > NOTES_WINDOW_LIMIT {
		if direction == .Older {
			hi, after = NOTES_WINDOW_LIMIT, true
		} else {
			lo, before = total - NOTES_WINDOW_LIMIT, true
		}
	}
	if lo < hi {
		first, last: ^marmot.Timeline_Message_Record
		if lo < len(left) {first = left[lo]} else {first = right[lo - len(left)]}
		if hi <= len(left) {last = left[hi - 1]} else {last = right[hi - 1 - len(left)]}
		window.first = notes_timeline_cursor(job, first)
		last_cursor := notes_timeline_cursor(job, last)
		if edge == .Older && !after {
			after, status = notes_timeline_more(job, .Newer, &last_cursor)
		} else if edge == .Newer && !before {
			before, status = notes_timeline_more(job, .Older, &window.first)
		}
		if status != .OK {return status}
		if after {
			if direction != .None || window.upper.group == nil {window.upper = last_cursor}
		} else {window.upper = {}}
	} else {window.upper = {}}
	window.limit = max(window.limit, hi - lo)
	records := make([]marmot.Timeline_Message_Record, hi - lo)
	for i in lo ..< hi {
		records[i - lo] = i < len(left) ? left[i]^ : right[i - len(left)]^
	}
	owned.page = {raw_data(records), uint(len(records)), before, after}
	out^ = &owned.page
	return .OK
}
