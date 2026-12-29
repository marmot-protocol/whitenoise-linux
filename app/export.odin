// Chat transcript and contact list exports. Each builds the whole
// file in memory and hands it to start_blob_save, so the user picks
// the destination in the native save dialog.
//
//   members panel → export_chat (HTML with inlined images and
//                   raw-event panels, or plain Markdown)
//   contacts rail → export_contacts (CSV or JSON)
package main

import "core:encoding/base64"
import "core:encoding/csv"
import "core:encoding/json"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:sync"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

Transcript_Kind :: enum {
	Html,
	Markdown,
}

Contacts_Kind :: enum {
	Csv,
	Json,
}

@(private)
Contacts_File_Row :: struct {
	name, npub, nickname: string,
	blocked:              bool,
}

// Parse the complete document before following anyone. Strings belong to the
// supplied allocator, which the import worker resets after the batch finishes.
@(private)
contacts_parse :: proc(
	data: []u8,
	kind: Contacts_Kind,
) -> (
	rows: [dynamic]Contacts_File_Row,
	error: string,
	record: int,
) {
	rows = make([dynamic]Contacts_File_Row, context.temp_allocator)
	if kind == .Json {
		value, err := json.parse(data, allocator = context.temp_allocator)
		if err !=
		   nil {return rows, N_("Couldn't import contacts. Choose a valid contacts JSON export."), 0}
		defer json.destroy_value(value, allocator = context.temp_allocator)
		items, ok := value.(json.Array)
		if !ok {return rows, N_("Couldn't import contacts. Choose a JSON array of contact records."), 0}
		for item, i in items {
			object, is_object := item.(json.Object)
			name, has_name := object["name"].(json.String)
			npub, has_npub := object["npub"].(json.String)
			nickname, has_nickname := object["nickname"].(json.String)
			blocked, has_blocked := object["blocked"].(json.Boolean)
			if !is_object ||
			   len(object) != 4 ||
			   !has_name ||
			   !has_npub ||
			   !has_nickname ||
			   !has_blocked {
				return rows,
					N_(
						"Couldn't import contacts. Fix JSON record %d: name, npub and nickname must be strings, and blocked must be true or false.",
					),
					i + 1
			}
			append(
				&rows,
				Contacts_File_Row {
					strings.clone(string(name), context.temp_allocator),
					strings.clone(string(npub), context.temp_allocator),
					strings.clone(string(nickname), context.temp_allocator),
					bool(blocked),
				},
			)
		}
		return
	}
	reader := csv.Reader {
		fields_per_record   = 4,
		reuse_record        = true,
		reuse_record_buffer = true,
	}
	csv.reader_init_with_string(&reader, string(data), context.temp_allocator)
	defer csv.reader_destroy(&reader)
	header, err := csv.read(&reader)
	if err != nil ||
	   len(header) != 4 ||
	   header[0] != "name" ||
	   header[1] != "npub" ||
	   header[2] != "nickname" ||
	   header[3] != "blocked" {
		return rows,
			N_("Couldn't import contacts. Use the CSV header name,npub,nickname,blocked."),
			0
	}
	for i := 1;; i += 1 {
		fields, err := csv.read(&reader)
		if csv.is_io_error(err, .EOF) {break}
		if err != nil {
			return rows,
				N_(
					"Couldn't import contacts. Fix CSV record %d: use four fields and double quotes inside quoted fields.",
				),
				i
		}
		if fields[3] != "true" && fields[3] != "false" {
			return rows,
				N_("Couldn't import contacts. Set blocked to true or false in CSV record %d."),
				i
		}
		append(
			&rows,
			Contacts_File_Row {
				strings.clone(fields[0], context.temp_allocator),
				strings.clone(fields[1], context.temp_allocator),
				strings.clone(fields[2], context.temp_allocator),
				fields[3] == "true",
			},
		)
	}
	return
}

// Escape text landing inside an HTML element or attribute.
html_esc :: proc(text: string) -> string {
	esc, _ := strings.replace_all(text, "&", "&amp;", context.temp_allocator)
	esc, _ = strings.replace_all(esc, "<", "&lt;", context.temp_allocator)
	esc, _ = strings.replace_all(esc, ">", "&gt;", context.temp_allocator)
	esc, _ = strings.replace_all(esc, "\"", "&quot;", context.temp_allocator)
	return esc
}

@(private)
export_drain :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.transcript == nil || ui.transcript.folder == nil {
		path, _, _ := rl.PickedFolder()
		delete(path)
	}
	job := ui.transcript
	if job == nil {return}
	if ui.account_ref != job.account {job.stale = true}
	if job.folder != nil {
		folder_export_drain(ui, client, job)
		return
	}
	if job.worker != nil {
		if !thread.is_done(job.worker) {return}
		thread.join(job.worker)
		thread.destroy(job.worker)
		job.worker = nil
		if job.stale {export_stop(ui); return}
		if job.reading {
			if len(job.pages) != len(job.groups) {
				set_status(ui, tr("Couldn't export the chat. Please try again."), .Error)
				export_stop(ui)
				return
			}
			export_pages_snapshot(ui, job, job.pages[:])
			transcript_pages_free(job)
			job.reading = false
		} else {
			title, _ := strings.replace_all(job.title, "/", "-", context.temp_allocator)
			start_blob_save(
				fmt.tprintf("%s.%s", title, job.kind == .Html ? "html" : "md"),
				job.bytes,
				take_ownership = true,
			)
			job.bytes = nil
			export_stop(ui)
			return
		}
	}
	if job.stale {export_stop(ui); return}
	if !job.presented {return}
	job.worker = thread.create(job.reading ? transcript_read : transcript_worker)
	job.worker.data = job
	thread.start(job.worker)
}

// A row export reads its own window without changing the selected conversation.
// The open chat can reuse its already loaded window.
export_chat :: proc(ui: ^Ui_State, client: ^marmot.Client, kind: Transcript_Kind, index := -1) {
	if ui.transcript != nil {return}
	index := index >= 0 ? index : ui.selected
	if index < 0 || index >= len(ui.chats) {return}
	chat := ui.chats[index]
	hold_media := chat_holds_media(chat)
	if hold_media && kind == .Html {return}

	ui.transcript = new(Transcript_Job)
	ui.transcript^ = {
		client           = client,
		account          = strings.clone(ui.account_ref),
		title            = strings.clone(chat.title),
		kind             = kind,
		reading          = index != ui.selected || ui.timeline_loading || timeline_page == nil,
		result_allocator = reload_allocator(),
	}
	job := ui.transcript
	if !job.reading {
		if hold_media {
			export_pages_snapshot(ui, job, []^marmot.Timeline_Page{timeline_page})
		} else {
			transcript_snapshot(ui, job, timeline_page)
		}
		return
	}
	sources: []string
	if chat.group_id == ui.notes_primary {sources = ui.notes_groups[:]}
	if len(sources) == 0 {sources = []string{chat.group_id}}
	job.groups = make([]string, len(sources))
	for &group, i in job.groups {group = strings.clone(sources[i])}
}

@(private)
export_progress :: proc(ui: ^Ui_State) {
	job := ui.transcript
	if job == nil {return}
	job.presented = true
	completed := sync.atomic_load(&job.completed)
	if nendo.box(nendo.id("TranscriptProgress"))(
	{width = nendo.grow(), direction = .Column, padding = {12, 12, 8, 8}, gap = 6, color = PANEL},
	) {
		label :=
			job.kind == .Html ? tr("Preparing HTML export...") : tr("Preparing Markdown export...")
		if job.reading {label = tr("Loading messages for export...")}
		if f := job.folder; f != nil {
			label = f.mode == .Account ? tr("Exporting chats...") : tr("Exporting attachments...")
			if f.path == "" {label = tr("Choose a folder for the export.")}
		}
		nendo.text(
			fmt.tprintf("%s %s", label, job.title),
			{font = FONT_BODY, size = 13, color = TEXT},
		)
		if job.total > 0 {
			nendo.text(
				fmt.tprintf(job.folder != nil ? tr("Chats processed: %d of %d") : tr("Images processed: %d of %d"), completed, job.total),
				{font = FONT_BODY, size = 12, color = TEXT_LO},
			)
		} else {
			nendo.text(
				tr("Progress is indeterminate."),
				{font = FONT_BODY, size = 12, color = TEXT_LO},
			)
		}
		if nendo.box(nendo.id("TranscriptProgressTrack"))(
		{width = nendo.grow(), height = nendo.fixed(4), color = ROW_BG},
		) {
			if job.total == 0 {
				anim_moving += 1
				phase := f32(0.375 * (1 + math.sin(rl.GetTime() * 3)))
				if nendo.box(nendo.id("TranscriptProgressSpace"))(
				{width = nendo.percent(phase), height = nendo.fixed(4)},
				) {}
			}
			fraction := job.total > 0 ? f32(completed) / f32(job.total) : f32(0.25)
			if nendo.box(nendo.id("TranscriptProgressFill"))(
			{width = nendo.percent(fraction), height = nendo.fixed(4), color = ACCENT},
			) {}
		}
	}
}

TRANSCRIPT_CSS :: `body{background:#15151a;color:#e6e6ea;font:14px/1.5 sans-serif;max-width:720px;margin:0 auto;padding:24px}
h1{font-size:20px}
.msg{border-bottom:1px solid #2a2a32;padding:10px 0}
.sender{font-weight:700}
.mine .sender{color:#7ee0c0}
.when{color:#8a8a95;font-size:12px}
.sys,.deleted{color:#8a8a95;font-style:italic}
.sys{padding:6px 0}
.att{color:#8a8a95;font-size:12px}
img{max-width:100%;border-radius:8px;margin-top:6px}
details{margin-top:6px}
summary{color:#8a8a95;font-size:12px;cursor:pointer}
pre{background:#1d1d24;padding:10px;border-radius:8px;overflow-x:auto;font-size:11px;white-space:pre-wrap}`

transcript_html :: proc(job: ^Transcript_Job, b: ^strings.Builder) {
	fmt.sbprintf(
		b,
		"<!doctype html>\n<html><head><meta charset=\"utf-8\">\n<title>%s</title>\n<style>%s</style></head>\n<body>\n<h1>%s</h1>\n",
		html_esc(job.title),
		TRANSCRIPT_CSS,
		html_esc(job.title),
	)

	for msg in job.messages {
		if msg.system {
			fmt.sbprintf(
				b,
				"<div class=\"sys\">%s <span class=\"when\">%s</span></div>\n",
				html_esc(msg.body),
				msg.at_full,
			)
			continue
		}
		fmt.sbprintf(
			b,
			"<div class=\"msg%s\">\n<span class=\"sender\">%s</span> <span class=\"when\">%s</span>\n",
			msg.mine ? " mine" : "",
			html_esc(msg.sender),
			msg.at_full,
		)
		if msg.deleted {
			strings.write_string(b, "<div class=\"deleted\">Message deleted.</div>\n</div>\n")
			continue
		}
		if len(msg.body) > 0 {
			body, _ := strings.replace_all(
				html_esc(msg.body),
				"\n",
				"<br>",
				context.temp_allocator,
			)
			fmt.sbprintf(b, "<div class=\"body\">%s</div>\n", body)
		}
		record := msg.record
		for att in msg.attachments {
			if att.rejection != "" {
				fmt.sbprintf(b, "<div class=\"att\">%s</div>\n", html_esc(att.rejection))
			} else if strings.has_prefix(media_type_for(att.name), "image/") {
				inline_image(job, record, att, b)
				sync.atomic_add(&job.completed, 1)
				frame_wake()
			} else {
				fmt.sbprintf(b, "<div class=\"att\">%s</div>\n", html_esc(att.name))
			}
		}
		if record != nil {
			fmt.sbprintf(
				b,
				"<details><summary>Raw event</summary><pre>%s</pre></details>\n",
				html_esc(record_json(record, context.temp_allocator)),
			)
		}
		strings.write_string(b, "</div>\n")
		free_all(context.temp_allocator)
	}
	strings.write_string(b, "</body></html>\n")
}

// Re-download one image attachment and inline it as a data URI; a
// failed download degrades to a visible note.
inline_image :: proc(
	job: ^Transcript_Job,
	record: ^marmot.Timeline_Message_Record,
	att: Transcript_Attachment,
	b: ^strings.Builder,
) {
	result: ^marmot.Media_Download_Result
	if att.reference == nil ||
	   marmot.download_media(
		   job.client,
		   strings.clone_to_cstring(job.account, context.temp_allocator),
		   record.group_id_hex,
		   record.message_id_hex,
		   att.reference,
		   &result,
	   ) !=
		   .OK {
		fmt.sbprintf(b, "<div class=\"att\">%s (image unavailable)</div>\n", html_esc(att.name))
		return
	}
	defer marmot.media_download_result_free(result)
	mime := verified_image_mime(result.verification.kind)
	if mime == "" {
		fmt.sbprintf(b, "<div class=\"att\">%s (image unavailable)</div>\n", html_esc(att.name))
		return
	}

	encoded := base64.encode(
		result.plaintext[:result.plaintext_len],
		base64.ENC_TABLE,
		context.temp_allocator,
	)
	fmt.sbprintf(
		b,
		"<img alt=\"%s\" src=\"data:%s;base64,%s\">\n",
		html_esc(att.name),
		mime,
		encoded,
	)
}

@(private)
transcript_md :: proc(job: ^Transcript_Job, b: ^strings.Builder) {
	fmt.sbprintfln(b, "# %s", job.title)
	for msg in job.messages {
		strings.write_string(b, "\n")
		if msg.system {
			fmt.sbprintfln(b, "_%s_ · %s", msg.body, msg.at_full)
			continue
		}
		fmt.sbprintfln(b, "**%s** · %s", msg.sender, msg.at_full)
		if msg.deleted {
			fmt.sbprintln(b, "_Message deleted._")
			continue
		}
		if len(msg.body) > 0 {
			fmt.sbprintln(b, msg.body)
		}
		for slot in msg.attachments {
			if slot.rejection != "" {
				fmt.sbprintfln(b, "_%s_", slot.rejection)
			} else if job.folder == nil && strings.has_prefix(media_type_for(slot.name), "image/") {
				fmt.sbprintfln(b, "![%s](attachment)", slot.name)
			} else if job.folder != nil {
				fmt.sbprintln(b, slot.name)
			}
		}
	}
}

export_contacts :: proc(ui: ^Ui_State, kind: Contacts_Kind) {
	b := strings.builder_make(context.temp_allocator)

	if kind == .Csv {
		strings.write_string(&b, "name,npub,nickname,blocked\n")
		for contact in ui.contacts {
			csv_field(&b, contact.name)
			strings.write_byte(&b, ',')
			csv_field(&b, contact.npub)
			strings.write_byte(&b, ',')
			csv_field(&b, ui.nicknames[contact.id_hex])
			fmt.sbprintf(&b, ",%t\n", ui.blocked[contact.id_hex])
		}
	} else {
		rows := make([dynamic]Contacts_File_Row, context.temp_allocator)
		for contact in ui.contacts {
			append(
				&rows,
				Contacts_File_Row {
					contact.name,
					contact.npub,
					ui.nicknames[contact.id_hex],
					ui.blocked[contact.id_hex],
				},
			)
		}
		data, err := json.marshal(
			rows[:],
			{pretty = true, use_spaces = true, spaces = 2},
			context.temp_allocator,
		)
		if err != nil {
			set_status(ui, tr("Couldn't export contacts. Please try again."), .Error)
			return
		}
		strings.write_bytes(&b, data)
	}

	start_blob_save(kind == .Csv ? "contacts.csv" : "contacts.json", b.buf[:])
}

// One CSV field, quoted, inner quotes doubled.
csv_field :: proc(b: ^strings.Builder, value: string) {
	strings.write_byte(b, '"')
	for ch in value {
		if ch == '"' {
			strings.write_byte(b, '"')
		}
		strings.write_rune(b, ch)
	}
	strings.write_byte(b, '"')
}
