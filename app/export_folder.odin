package main

import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"

import marmot "../marmot"
import rl "sdlrl"

@(private)
FOLDER_EXPORT_SUPPORTED :: ODIN_OS != .OpenBSD && ODIN_PLATFORM_SUBTARGET != .Android

@(private)
Folder_Export_Mode :: enum {Account, Attachments}

@(private)
Folder_Export :: struct {
	mode: Folder_Export_Mode,
	path, output: string,
	list: ^marmot.Presented_Chat_List,
	rows: [dynamic]int,
	cancel: bool, // atomic
	failed, hold_media: bool,
	saved, skipped: int,
}

@(private)
folder_export_error :: proc(ui: ^Ui_State, message: string) {
	set_status(ui, message, .Error)
	ui.folder_export_error = message
}

@(private)
folder_export_title :: proc(ui: ^Ui_State, item: ^marmot.Presented_Chat_Row) -> string {
	members := item.row.archived ? ui.archive_members : ui.chat_members
	kind, peer := chat_row_identity(item, ui.account_ref, members)
	if kind == .DIRECT && item.row.pending_confirmation {peer = string(item.presentation.peer_id)}
	title := chat_row_title(ui, item, kind, peer)
	return strings.trim(title, " .") == "" ? "chat" : title
}

@(private)
start_folder_export :: proc(ui: ^Ui_State, mode: Folder_Export_Mode) {
	if !FOLDER_EXPORT_SUPPORTED || ui.transcript != nil || ui.account_ref == "" {return}
	if mode == .Attachments {
		if ui.selected < 0 || ui.selected >= len(ui.chats) || chat_holds_media(ui.chats[ui.selected]) {return}
	}
	if !rl.OpenFolderDialog() {
		folder_export_error(ui, tr("Close the open folder picker and try again."))
		return
	}
	if ui.banner == ui.folder_export_error {ui.banner = ""}
	ui.folder_export_error = ""
	job := new(Transcript_Job)
	job.result_allocator = reload_allocator()
	job.account = strings.clone(ui.account_ref)
	job.kind = .Markdown
	job.folder = new(Folder_Export)
	job.folder.mode = mode
	ui.transcript = job
	if mode == .Attachments {
		chat := ui.chats[ui.selected]
		folder_export_chat(ui, job, chat.group_id, chat.title)
	}
}

@(private)
folder_export_chat :: proc(ui: ^Ui_State, job: ^Transcript_Job, group, title: string) {
	job.title = strings.clone(title)
	sources := []string{group}
	if group == ui.notes_primary && len(ui.notes_groups) > 0 {sources = ui.notes_groups[:]}
	job.groups = make([]string, len(sources))
	for id, i in sources {job.groups[i] = strings.clone(id)}
	job.reading = true
}

@(private)
folder_export_free :: proc(f: ^Folder_Export) {
	if f.list != nil {marmot.presented_chat_list_free(f.list)}
	delete(f.rows)
	delete(f.path); delete(f.output)
	free(f)
}

// Use the account catalog, not the filtered rail or an already loaded archive.
// A logical Notes chat can have history in more than one group.
@(private)
folder_export_rows :: proc(ui: ^Ui_State, f: ^Folder_Export) {
	for &item, i in f.list.rows[:f.list.rows_len] {
		group := string(item.row.group_id_hex)
		if notes_destination(ui, group) == group {append(&f.rows, i)}
	}
}

@(private)
folder_export_drain :: proc(ui: ^Ui_State, client: ^marmot.Client, job: ^Transcript_Job) {
	f := job.folder
	if job.stale {
		sync.atomic_store(&f.cancel, true)
		if job.worker == nil || thread.is_done(job.worker) {export_stop(ui)}
		return
	}
	if f.path == "" {
		path, ready, failed := rl.PickedFolder()
		if !ready {return}
		if path == "" {
			if failed {folder_export_error(ui, tr("Couldn't open the folder picker. Please try again."))}
			export_stop(ui)
			return
		}
		f.path = path
		job.client = client
	}
	if !job.presented {return}
	if job.worker != nil {
		if !thread.is_done(job.worker) {return}
		thread.join(job.worker)
		thread.destroy(job.worker)
		job.worker = nil
		if f.failed {
			folder_export_error(ui, tr("Couldn't finish the export. Check the destination and try again."))
			export_stop(ui)
			return
		}
		if job.reading {
			export_pages_snapshot(ui, job, job.pages[:])
			transcript_pages_free(job)
			job.reading = false
		} else {
			if len(job.groups) == 0 {
				folder_export_rows(ui, f)
				job.total = len(f.rows)
			} else {
				transcript_clear(job)
				job.completed += 1
			}
			if job.completed >= len(f.rows) {
				summary := fmt.tprintf(tr("Attachments saved: %d. Skipped: %d."), f.saved, f.skipped)
				if f.mode == .Account {
					summary = fmt.tprintf(tr("Chats exported: %d. %s"), job.completed, summary)
				}
				set_status(ui, strings.clone(summary), .Info)
				when FOLDER_EXPORT_SUPPORTED {
					ui.status_reveal = strings.clone(f.output != "" ? f.output : f.path)
				}
				export_stop(ui)
				return
			}
			item := &f.list.rows[f.rows[job.completed]]
			row := &item.row
			title := folder_export_title(ui, item)
			f.hold_media = row.pending_confirmation || row.self_membership != .MEMBER
			folder_export_chat(ui, job, string(row.group_id_hex), title)
		}
	}
	job.worker = thread.create(folder_export_worker)
	job.worker.data = job
	thread.start(job.worker)
}

@(private)
folder_export_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Transcript_Job)(t.data)
	f := job.folder
	if !job.reading && len(job.groups) > 0 {
		f.failed = !folder_export_write(job)
		return
	}
	account := strings.clone_to_cstring(job.account, context.temp_allocator)
	if f.mode == .Account && f.list == nil {
		f.failed = marmot.presented_chat_list(job.client, account, true, &f.list) != .OK || f.list == nil
		return
	}
	for group in job.groups {
		query := marmot.Timeline_Message_Query {
			group_id_hex = strings.clone_to_cstring(group, context.temp_allocator),
			has_limit = true,
			limit = TL_PAGE,
		}
		for !sync.atomic_load(&f.cancel) {
			page: ^marmot.Timeline_Page
			if marmot.timeline_messages(job.client, account, &query, &page) != .OK || page == nil {
				f.failed = true
				return
			}
			append(&job.pages, page)
			if !page.has_more_before {break}
			if page.messages_len == 0 {f.failed = true; return}
			oldest := &page.messages[0]
			query.has_before, query.before = true, oldest.timeline_at
			query.before_message_id = oldest.message_id_hex
		}
	}
}

@(private)
export_basename :: proc(name: string, fallback := "attachment") -> string {
	b := strings.builder_make(context.temp_allocator)
	for ch in name {
		if len(b.buf) >= 180 {break}
		if ch < ' ' || ch == 127 || strings.contains_rune("/\\:*?\"<>|", ch) {
			strings.write_byte(&b, '_')
		} else {
			strings.write_rune(&b, ch)
		}
	}
	s := strings.trim(strings.to_string(b), " .")
	if s == "" {return fallback}
	return s
}

// Never replace user files or follow a pre-existing link. Preserve the extension
// on duplicate names, including collisions on case-insensitive filesystems.
@(private)
export_write_file :: proc(dir, name: string, data: []u8) -> bool {
	base := export_basename(name)
	ext := filepath.ext(base)
	for i := 1; i <= 10000; i += 1 {
		path := fmt.tprintf("%s/%s", dir, base)
		if i > 1 {path = fmt.tprintf("%s/%s (%d)%s", dir, base[:len(base)-len(ext)], i, ext)}
		file, err := os.open(path, {.Write, .Create, .Excl}, {.Read_User, .Write_User})
		if err == .Exist {continue}
		if err != nil {return false}
		n, write_err := os.write(file, data)
		if os.close(file) != nil || write_err != nil || n != len(data) {
			os.remove(path)
			return false
		}
		return true
	}
	return false
}

@(private)
folder_export_write :: proc(job: ^Transcript_Job) -> bool {
	f := job.folder
	if sync.atomic_load(&f.cancel) {return false}
	dir := f.path
	defer {if dir != f.path {delete(dir)}}
	if f.mode == .Account {
		if f.output == "" {
			for i := 1; i <= 10000; i += 1 {
				root := fmt.tprintf("%s/White Noise (%d)", f.path, i)
				err := os.make_directory(root, {.Read_User, .Write_User, .Execute_User})
				if err == .Exist {continue}
				if err != nil {return false}
				f.output = strings.clone(root, job.result_allocator)
				break
			}
			if f.output == "" {return false}
		}
		dir = fmt.aprintf("%s/%04d %s", f.output, job.completed + 1, export_basename(job.title, "chat"))
		if os.make_directory(dir, {.Read_User, .Write_User, .Execute_User}) != nil {return false}
		b := strings.builder_make(context.temp_allocator)
		transcript_md(job, &b)
		if !export_write_file(dir, "chat.md", b.buf[:]) {return false}
	}
	for msg in job.messages {
		for att in msg.attachments {
			if sync.atomic_load(&f.cancel) {return false}
			defer free_all(context.temp_allocator)
			f.skipped += 1
			if f.hold_media || !cache_key_ok(att.cache_key) {continue}
			sealed, err := os.read_entire_file(cache_path(att.cache_key), context.temp_allocator)
			if err != nil {continue}
			data, ok := vault_open_blob(sealed, context.temp_allocator)
			if !ok {continue}
			digest := hash.hash_bytes(.SHA256, data, context.temp_allocator)
			if string(hex.encode(digest, context.temp_allocator)) != att.cache_key {continue}
			if !export_write_file(dir, att.name, data) {return false}
			f.skipped -= 1
			f.saved += 1
		}
	}
	return true
}
