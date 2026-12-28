// Attachment saving: any media reference on any message can be saved
// to disk. Entry points are the unsupported-file chip (click) and the
// per-attachment "Save …" rows in the message context menu. Both open
// the native save dialog; when the path arrives, a worker fetches the
// bytes from the record and writes them (attachment_fetch.odin).
//
//   chip / ctx row → start_att_save (looks up the name before opening the dialog)
//   frame loop     → rl.SavedFiles() → save_attachment (starts the fetch)
package main

import "core:fmt"
import "core:strings"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// One attachment pick: enough to re-find the media reference later
// (records are freed after every timeline load, so nothing marmot
// owns can be retained).
Att_Pick :: struct {
	group:  string,
	msg_id: string,
	index:  int, // position in the record's media list
	name:   string,
}

att_hover: Att_Pick // chip under the pointer, rebound every build
pending_save: Att_Pick // owns its strings; set while a dialog is open
pending_save_account: string
pending_blob: []u8 // in-memory save source (preview modal); nil = record-based
@(private)
save_name_job: ^Attachment_Fetch // only this lookup may open a dialog

// Save bytes already in memory (an archive entry in the preview
// modal); no re-fetch when the path arrives.
start_blob_save :: proc(name: string, bytes: []u8, take_ownership := false) {
	save_name_job = nil
	backup_saving = false // a cancelled backup dialog must not stamp this one
	delete(pending_blob)
	if take_ownership {
		pending_blob = bytes
	} else {
		pending_blob = make([]u8, len(bytes))
		copy(pending_blob, bytes)
	}

	att_save_clear()
	pending_save.name = strings.clone(name)
	rl.SaveFileDialog(name)
}

start_att_save :: proc(ui: ^Ui_State, client: ^marmot.Client, pick: Att_Pick) {
	job := fetch_start(ui, client, .Save_Name, pick)
	save_name_job = job
	if job == nil {
		set_status(ui, fmt.aprintf(tr("Couldn't save %s. Please try again."), pick.name), .Error)
		return
	}
	toast(ui, fmt.tprintf(tr("Checking this device for %s…"), pick.name))
	ui.toast_busy = true
	job.busy_toast = strings.clone(ui.toast)
}

@(private)
att_save_dialog :: proc(job: ^Attachment_Fetch) {
	backup_saving = false
	delete(pending_blob)
	pending_blob = nil
	att_save_clear()
	pending_save = {
		group  = job.group,
		msg_id = job.msg_id,
		index  = job.index,
		name   = job.save_name,
	}
	pending_save_account = job.account
	job.group, job.msg_id, job.save_name, job.account = "", "", "", ""
	if pending_save.name == "" {pending_save.name = strings.clone(tr("Attachment"))}
	rl.SaveFileDialog(pending_save.name)
}

@(private)
att_save_clear :: proc() {
	delete(pending_save.group)
	delete(pending_save.msg_id)
	delete(pending_save.name)
	delete(pending_save_account)
	pending_save = {}
	pending_save_account = ""
}

// Corner download chip, always visible on touch layouts and otherwise hovered
// (call inside the tile's element block). Clicking it routes into
// the same save flow as the file chips; the tile handlers check
// att_hover so the click doesn't also trigger the tile's own action.
att_dl_button :: proc(id_str: string, id: u32, msg_id: string, att: int, name, group: string) {
	if !tap_size() && !hovered() {
		return
	}
	if nendo.box(nendo.id(id_str, id))(
	{
		width = nendo.fixed(tap_size() ? tap_min() : 26),
		height = nendo.fixed(tap_size() ? tap_min() : 26),
		align = {x = .Center, y = .Center},
		floating = {
			attach_to = .Parent,
			z = 6,
			offset = {-6, 6},
			attach = {element = .Right_Top, parent = .Right_Top},
		},
		color = {0, 0, 0, hovered() ? 210 : 150},
		radius = rr(13),
	},
	) {
		if hovered() {
			att_hover = {
				group  = group,
				msg_id = msg_id,
				index  = att,
				name   = name,
			}
		}
		nendo.text(ICON_DOWNLOAD, {font = FONT_ICON, size = 12, color = {255, 255, 255, 230}})
	}
}

// Attachment actions use the source group painted on the tile.
handle_att_click :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if att_hover.msg_id == "" || !mouse_released() {
		return
	}
	if ui.selected < 0 || ui.selected >= len(ui.chats) {
		return
	}
	pick := att_hover
	pick.group = message_group(ui, pick.group)
	if pick.group == "" {return}
	start_att_save(ui, client, pick)
}

// The dialog produced a destination: fetch and write it on a worker. A
// busy toast names the file until the result replaces it.
save_attachment :: proc(ui: ^Ui_State, client: ^marmot.Client, path: string) {
	defer att_save_clear()
	blob := pending_blob
	pending_blob = nil
	if blob == nil && (pending_save.msg_id == "" || pending_save_account != ui.account_ref) {
		return
	}
	job := fetch_start(ui, client, .Save, pending_save, path, blob)
	if job == nil {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't save %s. Please try again."), pending_save.name),
			.Error,
		)
		return
	}
	toast(ui, fmt.tprintf(tr("Saving %s…"), pending_save.name))
	ui.toast_busy = true
	job.busy_toast = strings.clone(ui.toast)
}

// The attachment reference in a timeline page. found reports whether the
// message is in the page at all, so a deleted one stops the search.
@(private)
page_media_ref :: proc(
	page: ^marmot.Timeline_Page,
	group, msg_id: string,
	index: int,
	source: ^cstring = nil,
) -> (
	reference: ^marmot.Media_Attachment_Reference,
	found: bool,
) {
	if page == nil {return}
	for i in 0 ..< page.messages_len {
		record := &page.messages[i]
		if string(record.message_id_hex) != msg_id ||
		   (record.group_id_hex != nil && string(record.group_id_hex) != group) {
			continue
		}
		if record.deleted || record.invalidation_status != nil {return nil, true}
		if source != nil {source^ = record.source_message_id_hex}
		return media_reference(record, index), true
	}
	return
}

// The file browser retains references outside the timeline's loaded window.
@(private)
group_file_ref :: proc(
	ui: ^Ui_State,
	group, msg_id: string,
	index: int,
	source: ^cstring = nil,
) -> ^marmot.Media_Attachment_Reference {
	job := group_files_job
	if job == nil || job.worker != nil || string(job.account) != ui.account_ref {return nil}
	for file in job.files {
		if string(file.group) == group &&
		   string(file.entry.message_id_hex) == msg_id &&
		   group_file_index(file) == index &&
		   group_file_matches(ui, file) {
			if source != nil {source^ = file.entry.source_message_id_hex}
			return group_file_reference(file)
		}
	}
	return nil
}
