package main

import "core:strings"
import "core:thread"
import "core:unicode"

import marmot "../marmot"
import sdl "vendor:sdl3"

@(private)
Member_List_Row :: struct {
	npub, name, display_name: string,
	admin:                    bool,
}

@(private)
member_list_csv :: proc(rows: []Member_List_Row, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "npub,name,display_name,admin\n")
	for row in rows {
		member_list_field(&b, row.npub)
		strings.write_byte(&b, ',')
		member_list_field(&b, member_list_name(row.name))
		strings.write_byte(&b, ',')
		member_list_field(&b, member_list_name(row.display_name))
		strings.write_string(&b, row.admin ? ",true\n" : ",false\n")
	}
	return strings.to_string(b)
}

@(private = "file")
member_list_field :: proc(b: ^strings.Builder, value: string) {
	if strings.contains_any(value, ",\"") {
		csv_field(b, value)
	} else {
		strings.write_string(b, value)
	}
}

// Keep names on one line and prevent leading spreadsheet formula markers.
@(private = "file")
member_list_name :: proc(value: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r in value {
		if !member_list_significant(r) {continue}
		if strings.contains_rune("=+-@", r) {strings.write_byte(&b, '\'')}
		break
	}
	prefix_len := strings.builder_len(b)
	space := false
	for r in value {
		switch {
		case r < 0x20 || (r >= 0x7f && r <= 0x9f) || member_list_space(r):
			space = true
		case r == 0x61c ||
		     (r >= 0x200e && r <= 0x200f) ||
		     (r >= 0x202a && r <= 0x202e) ||
		     (r >= 0x2066 && r <= 0x2069):
		case:
			if space && strings.builder_len(b) > prefix_len {strings.write_byte(&b, ' ')}
			space = false
			strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

// Non-graphic characters and graphic default ignorables do not hide a marker.
@(private = "file")
member_list_significant :: proc(r: rune) -> bool {
	switch r {
	case 0x034f,
	     0x115f ..=
	     0x1160,
	     0x17b4 ..=
	     0x17b5,
	     0x180b ..=
	     0x180d,
	     0x180f,
	     0x3164,
	     0xfe00 ..=
	     0xfe0f,
	     0xffa0,
	     0xe0100 ..=
	     0xe01ef:
		return false
	}
	return unicode.is_graphic(r) && !member_list_space(r)
}

// Match Android's Kotlin separators. Unlike unicode.is_space, these leave
// zero-width spaces and BOMs intact, and let the sanitizer drop bidi marks.
@(private = "file")
member_list_space :: proc(r: rune) -> bool {
	switch r {
	case ' ', 0xa0, 0x1680, 0x2000 ..= 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000:
		return true
	}
	return false
}

@(private = "file")
Member_List_Copy :: struct {
	worker:         ^thread.Thread,
	client:         ^marmot.Client,
	account, group: string,
	ids:            [dynamic]cstring,
	rows:           [dynamic]Member_List_Row,
	csv:            string,
	cancelled:      bool,
}

@(private = "file")
member_list_job: ^Member_List_Copy

@(private)
member_list_copying :: proc() -> bool {return member_list_job != nil}

@(private)
copy_member_list :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if member_list_job != nil || ui.selected < 0 || ui.selected >= len(ui.chats) {return}
	if ui.group_relays_status == .Failed {
		toast(ui, tr("Couldn't load group members. Please try again."))
		return
	}
	if members_job != nil || len(ui.members) == 0 {
		toast(ui, tr("The member list is still loading."))
		return
	}
	context.allocator = reload_allocator()
	job := new(Member_List_Copy)
	job.client = client
	job.account = strings.clone(ui.account_ref)
	job.group = strings.clone(ui.chats[ui.selected].group_id)
	seen := make(map[string]bool, allocator = context.temp_allocator)
	for member in ui.members {
		key := strings.to_lower(member.id_hex, context.temp_allocator)
		if seen[key] {continue}
		seen[key] = true
		append(&job.ids, strings.clone_to_cstring(member.id_hex))
		append(
			&job.rows,
			Member_List_Row{npub = strings.clone(member.npub), admin = member.is_admin},
		)
	}
	job.worker = thread.create(member_list_worker)
	job.worker.data = job
	member_list_job = job
	thread.start(job.worker)
}

@(private = "file")
member_list_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	job := (^Member_List_Copy)(t.data)
	defer frame_wake()
	defer free_all(context.temp_allocator)
	for id, i in job.ids {
		meta: ^marmot.User_Profile_Metadata
		if marmot.user_profile(job.client, id, &meta) != .OK {return}
		if meta == nil {continue}
		job.rows[i].name = strings.clone(string(meta.name), context.temp_allocator)
		job.rows[i].display_name = strings.clone(string(meta.display_name), context.temp_allocator)
		marmot.user_profile_metadata_free(meta)
	}
	job.csv = member_list_csv(job.rows[:])
}

@(private)
member_list_drain :: proc(ui: ^Ui_State) {
	job := member_list_job
	if job == nil {return}
	if !ui.show_members ||
	   ui.new_chat_open ||
	   ui.add_account_open ||
	   shell_page(ui) != .Chats ||
	   ui.selected < 0 ||
	   ui.selected >= len(ui.chats) ||
	   ui.account_ref != job.account ||
	   ui.chats[ui.selected].group_id != job.group {job.cancelled = true}
	if !thread.is_done(job.worker) {return}
	defer member_list_stop()
	if job.cancelled {return}
	if job.csv == "" ||
	   !sdl.SetClipboardText(strings.clone_to_cstring(job.csv, context.temp_allocator)) {
		toast(ui, tr("Couldn't copy the member list. Please try again."))
	} else {
		toast(ui, tr("Member list copied"))
	}
}

@(private)
member_list_cancel :: proc() {
	if member_list_job != nil {member_list_job.cancelled = true}
}

@(private)
member_list_stop :: proc() {
	job := member_list_job
	if job == nil {return}
	member_list_job = nil
	context.allocator = reload_allocator()
	thread.join(job.worker)
	thread.destroy(job.worker)
	for id in job.ids {delete(id)}
	for row in job.rows {delete(row.npub)}
	delete(job.ids); delete(job.rows)
	delete(job.account); delete(job.group); delete(job.csv)
	free(job)
}
