// Attachment bytes for a user action, fetched off the UI thread: a file
// saved through the save dialog, a tile opened in the preview modal, or a
// slide copied to the clipboard.
//
//   click / dialog → fetch_start: reference resolved in memory, busy shown
//   worker         → media_load (encrypted cache, else download); a save
//                    also writes the file
//   frame loop     → fetch_drain: status, preview_show or the clipboard
package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"

import marmot "../marmot"

@(private)
Fetch_Goal :: enum {
	Save,
	Open,
	Copy,
}

@(private)
Attachment_Phase :: enum u32 {Find, Cache, Download}

@(private)
Attachment_Fetch :: struct {
	worker:          ^thread.Thread,
	client:          ^marmot.Client,
	goal:            Fetch_Goal,
	account, group:  string,
	msg_id:          string,
	index:           int,
	name:            string,
	path:            string, // Save: the destination
	reference:       marmot.Media_Attachment_Reference, // cloned; unset until resolved
	has_reference:   bool,
	bytes:           []u8, // fetched, or a Save's bytes already in memory
	in_memory:       bool, // a Save of bytes the modal holds: no fetch
	ticket:          u64, // Open: only the latest request lands in the modal
	phase:           Attachment_Phase,
	pdf_page:        int, // Open: a PDF page to show fullscreen; -1 for none
	busy_toast:      string, // the toast this fetch raised, cleared when it lands
	ok:              bool,
}

@(private)
attachment_fetches: [dynamic]^Attachment_Fetch
@(private = "file")
fetch_open_ticket: u64

// The attachment reference held in memory: the open timeline's window,
// then the group file browser. retained reports that the window covers
// the chat, so a miss there is final rather than a reason to query.
@(private)
held_media_ref :: proc(
	ui: ^Ui_State,
	group, msg_id: string,
	index: int,
) -> (
	reference: ^marmot.Media_Attachment_Reference,
	retained: bool,
) {
	page := timeline_page
	if timeline_job == nil ||
	   string(timeline_job.group) != group ||
	   string(timeline_job.account) != ui.account_ref {page = nil}
	retained = page != nil
	found: bool
	reference, found = page_media_ref(page, msg_id, index)
	if found && reference == nil {return} 	// deleted or invalidated
	if reference == nil {reference = group_file_ref(ui, group, msg_id, index)}
	return
}

// Starts a fetch for pick, or returns nil when the attachment is known to
// be gone. A pick without a message saves `bytes`, which the job then owns.
@(private)
fetch_start :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	goal: Fetch_Goal,
	pick: Att_Pick,
	path := "",
	bytes: []u8 = nil,
) -> ^Attachment_Fetch {
	job := new(Attachment_Fetch)
	job^ = {
		client   = client,
		goal     = goal,
		account  = strings.clone(ui.account_ref),
		group    = strings.clone(pick.group),
		msg_id   = strings.clone(pick.msg_id),
		index    = pick.index,
		name     = strings.clone(pick.name),
		path     = strings.clone(path),
		bytes    = bytes,
		in_memory = pick.msg_id == "",
		pdf_page = -1,
	}
	if !job.in_memory {
		reference, retained := held_media_ref(ui, pick.group, pick.msg_id, pick.index)
		if reference != nil {
			job.reference, job.has_reference = media_ref_clone(reference), true
			job.phase = .Cache
		} else if retained || client == nil {
			fetch_free(job)
			return nil
		}
	}
	if goal == .Open {
		fetch_open_ticket += 1
		job.ticket = fetch_open_ticket
	}
	job.worker = thread.create(fetch_worker)
	job.worker.data = job
	append(&attachment_fetches, job)
	thread.start(job.worker)
	return job
}

@(private = "file")
fetch_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	defer free_all(context.temp_allocator)
	job := (^Attachment_Fetch)(t.data)
	if !job.in_memory {
		account := strings.clone_to_cstring(job.account, context.temp_allocator)
		group := strings.clone_to_cstring(job.group, context.temp_allocator)
		phase := job.goal == .Open ? &job.phase : nil
		if !job.has_reference {
			if !fetch_lookup(job, account, group) {return}
			if phase != nil {
				sync.atomic_store(phase, Attachment_Phase.Cache)
				frame_wake()
			}
		}
		bytes, ok := media_load(job.client, account, group, &job.reference, phase)
		if !ok {
			detail := marmot.last_error()
			defer delete(detail)
			fmt.eprintfln("media: download failed: %s", detail)
			return
		}
		job.bytes = bytes
	}
	if job.goal == .Save {
		job.ok = os.write_entire_file(job.path, job.bytes) == nil
		return
	}
	job.ok = true
}

// The chat was left after the pick: find the reference in its latest page.
@(private = "file")
fetch_lookup :: proc(job: ^Attachment_Fetch, account, group: cstring) -> bool {
	query := marmot.Timeline_Message_Query {
		group_id_hex = group,
		has_limit    = true,
		limit        = 100,
	}
	page: ^marmot.Timeline_Page
	if marmot.timeline_messages(job.client, account, &query, &page) != .OK {return false}
	defer marmot.timeline_page_free(page)
	reference, _ := page_media_ref(page, job.msg_id, job.index)
	if reference == nil {return false}
	job.reference, job.has_reference = media_ref_clone(reference), true
	return true
}

// Finishes every landed fetch. Runs on the frame loop.
@(private)
fetch_drain :: proc(ui: ^Ui_State) {
	for i := 0; i < len(attachment_fetches); {
		job := attachment_fetches[i]
		if !thread.is_done(job.worker) {
			i += 1
			continue
		}
		ordered_remove(&attachment_fetches, i)
		fetch_finish(ui, job)
		fetch_free(job)
	}
}

@(private = "file")
fetch_finish :: proc(ui: ^Ui_State, job: ^Attachment_Fetch) {
	if job.busy_toast != "" && ui.toast_busy && ui.toast == job.busy_toast {
		ui.toast_busy, ui.toast_until = false, 0
	}
	// The chip's size label learns from any download that passes by.
	if sha := job.reference.plaintext_sha256; job.ok && sha != nil && string(sha) not_in blob_sizes {
		blob_sizes[strings.clone(string(sha))] = i64(len(job.bytes))
	}
	switch job.goal {
	case .Save:
		if !job.ok {
			set_status(ui, fmt.aprintf(tr("Couldn't save %s. Please try again."), job.name), .Error)
			return
		}
		set_status(ui, fmt.aprintf(tr("Saved %s."), job.path), .Info)
		status_reveal_file(ui, job.path)
	case .Open:
		// A newer open, or a closed modal, supersedes this one.
		if job.ticket != fetch_open_ticket || !preview_shown || preview.kind != .Downloading {
			return
		}
		if !job.ok {
			preview.kind = .Attachment_Failed
			return
		}
		preview_show(job.name, job.bytes, pdf_page = job.pdf_page)
		job.bytes = nil
	case .Copy:
		if !job.ok {
			toast(ui, fmt.tprintf(tr("Couldn't copy %s. Please try again."), job.name))
			return
		}
		preview_copy_bytes(ui, job.name, job.bytes)
	}
}

// Whether a fetch for goal is still on its way.
@(private)
fetch_running :: proc(goal: Fetch_Goal) -> bool {
	for job in attachment_fetches {if job.goal == goal {return true}}
	return false
}

@(private)
fetch_open_phase :: proc(account: string) -> Attachment_Phase {
	#reverse for job in attachment_fetches {
		if job.goal == .Open && job.ticket == fetch_open_ticket && job.account == account {
			return sync.atomic_load(&job.phase)
		}
	}
	return .Find
}

// Joins every fetch. Runs at session stop, before the client is freed.
@(private)
fetch_stop :: proc() {
	for job in attachment_fetches {fetch_free(job)}
	delete(attachment_fetches)
	attachment_fetches = {}
}

@(private = "file")
fetch_free :: proc(job: ^Attachment_Fetch) {
	if job.worker != nil {
		thread.join(job.worker)
		thread.destroy(job.worker)
	}
	if job.has_reference {media_ref_free(&job.reference)}
	delete(job.bytes)
	delete(job.account)
	delete(job.group)
	delete(job.msg_id)
	delete(job.name)
	delete(job.path)
	delete(job.busy_toast)
	free(job)
}
