package main

import "core:mem"
import "core:slice"
import "core:strings"
import "core:thread"

import marmot "../marmot"

@(private)
Transcript_Attachment :: struct {
	name, rejection: string,
	reference:       ^marmot.Media_Attachment_Reference,
}

@(private)
Transcript_Message :: struct {
	body, sender, at_full: string,
	system, mine, deleted: bool,
	attachments:           []Transcript_Attachment,
	record:                ^marmot.Timeline_Message_Record,
}

@(private)
Transcript_Job :: struct {
	worker:                ^thread.Thread,
	client:                ^marmot.Client,
	account, title:        string,
	groups:                []string,
	kind:                  Transcript_Kind,
	stale, presented:      bool,
	reading:               bool,
	pages:                 [dynamic]^marmot.Timeline_Page,
	messages:              []Transcript_Message,
	images, completed:     int, // completed is atomic; images is fixed before start
	bytes:                 []u8,
	result_allocator:      mem.Allocator,
}

// Own only the raw-event projection, never pointers into the live timeline.
@(private)
transcript_record_strings :: proc(r: ^marmot.Timeline_Message_Record) -> [10]^cstring {
	return {
		&r.message_id_hex,
		&r.source_message_id_hex,
		&r.direction,
		&r.group_id_hex,
		&r.sender,
		&r.plaintext,
		&r.reply_to_message_id_hex,
		&r.media_json,
		&r.deleted_by_message_id_hex,
		&r.invalidation_status,
	}
}

@(private)
transcript_reference_strings :: proc(r: ^marmot.Media_Attachment_Reference) -> [8]^cstring {
	return {
		&r.ciphertext_sha256,
		&r.plaintext_sha256,
		&r.nonce_hex,
		&r.file_name,
		&r.media_type,
		&r.source_epoch_identity,
		&r.dim,
		&r.thumbhash,
	}
}

@(private)
transcript_snapshot :: proc(ui: ^Ui_State, job: ^Transcript_Job, page: ^marmot.Timeline_Page) {
	Key :: struct {group, id: string}
	records := make(map[Key]^marmot.Timeline_Message_Record, int(page.messages_len), context.temp_allocator)
	for &record in page.messages[:page.messages_len] {
		if record.message_id_hex != nil {
			records[{string(record.group_id_hex), string(record.message_id_hex)}] = &record
		}
	}
	job.messages = make([]Transcript_Message, len(ui.messages))
	for msg, i in ui.messages {
		transcript_message(job, &job.messages[i], msg, records[{msg.group, msg.id}])
	}
}

@(private)
transcript_message :: proc(
	job: ^Transcript_Job,
	out: ^Transcript_Message,
	msg: Msg_Ui,
	record: ^marmot.Timeline_Message_Record,
) {
	out^ = {
		body    = strings.clone(msg.body),
		sender  = strings.clone(msg.sender),
		at_full = strings.clone(msg.at_full),
		system  = msg.system,
		mine    = msg.mine,
		deleted = msg.deleted,
	}
	if msg.system || msg.deleted {return}
	if record != nil {
		r := new(marmot.Timeline_Message_Record)
		r^ = {
			kind        = record.kind,
			timeline_at = record.timeline_at,
			received_at = record.received_at,
			deleted     = record.deleted,
			tags_len    = record.tags_len,
		}
		sources := transcript_record_strings(record)
		for field, j in transcript_record_strings(r) {
			if src := sources[j]^; src != nil {field^ = strings.clone_to_cstring(string(src))}
		}
		tags := make([]marmot.Message_Tag, record.tags_len)
		for &tag, j in tags {
			values := make([]cstring, record.tags[j].values_len)
			for &value, k in values {value = strings.clone_to_cstring(string(record.tags[j].values[k]))}
			tag = {raw_data(values), uint(len(values))}
		}
		r.tags = raw_data(tags)
		out.record = r
	}
	out.attachments = make([]Transcript_Attachment, len(msg.attachments))
	for slot, j in msg.attachments {
		att := &out.attachments[j]
		att.name = strings.clone(slot.name)
		if slot.state == .Rejected {
			// Locale can change during export. Translate on the UI thread.
			att.rejection = strings.clone(tr(slot.rejection))
		} else if strings.has_prefix(media_type_for(slot.name), "image/") {
			job.images += 1
			if reference := media_reference(record, j); reference != nil {
				att.reference = new(marmot.Media_Attachment_Reference)
				att.reference^ = reference^
				for field in transcript_reference_strings(att.reference) {
					if field^ != nil {field^ = strings.clone_to_cstring(string(field^))}
				}
				locators := make([]marmot.Media_Locator, reference.locators_len)
				for &locator, k in locators {
					locator = {
						strings.clone_to_cstring(string(reference.locators[k].kind)),
						strings.clone_to_cstring(string(reference.locators[k].value)),
					}
				}
				att.reference.locators = raw_data(locators)
			}
		}
	}
}

@(private)
transcript_read :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Transcript_Job)(t.data)
	account := strings.clone_to_cstring(job.account, context.temp_allocator)
	for group in job.groups {
		query := marmot.Timeline_Message_Query {
			group_id_hex = strings.clone_to_cstring(group, context.temp_allocator),
			has_limit    = true,
			limit        = TL_PAGE,
		}
		page: ^marmot.Timeline_Page
		if marmot.timeline_messages(job.client, account, &query, &page) != .OK || page == nil {
			return
		}
		append(&job.pages, page)
	}
}

// A row export projects just transcript data, without touching the live timeline,
// selection, media views, or conversation navigation.
@(private)
export_pages_snapshot :: proc(ui: ^Ui_State, job: ^Transcript_Job, pages: []^marmot.Timeline_Page) {
	Row :: struct {
		record: ^marmot.Timeline_Message_Record,
		class:  Record_Class,
	}
	rows := make([dynamic]Row, context.temp_allocator)
	for page in pages {
		for &record in page.messages[:page.messages_len] {
			class := timeline_record_class(&record, string(record.plaintext))
			if class == .Modifier ||
			   class == .Hidden ||
			   class == .Webxdc ||
			   message_hidden(ui.hidden, string(record.group_id_hex), string(record.message_id_hex)) ||
			   ui.blocked[string(record.sender)] {continue}
			append(&rows, Row{&record, class})
		}
	}
	less :: proc(a, b: Row) -> bool {return a.record.timeline_at < b.record.timeline_at}
	if len(pages) > 1 {
		slice.stable_sort_by(rows[:], less)
	} else {
		slice.sort_by(rows[:], less)
	}
	job.messages = make([]Transcript_Message, len(rows))
	for row, i in rows {
		record := row.record
		sender := string(record.sender)
		msg := Msg_Ui {
			sender  = job.kind == .Markdown ? sender_label(sender) : dm_title(job.client, sender),
			body    = string(record.plaintext),
			at_full = format_full(record.timeline_at),
			mine    = message_is_mine(record.direction, record.sender, job.account),
			deleted = record.deleted,
		}
		if record.deleted {
			msg.body = ""
		} else {
			if row.class == .System && record.group_system != nil {
				msg.system = true
				msg.body = system_text(job.kind == .Markdown ? nil : job.client, record.group_system)
			}
			if record.poll != nil {msg.body = string(record.poll.question)}
			for outcome in record.media[:record.media_len] {
				slot: Att_Slot
				if outcome.tag == .REJECTED {
					slot.state = .Rejected
					slot.rejection = media_rejection_text(outcome.body.rejected.rejection.kind)
				} else {
					slot.name = string(outcome.body.accepted.reference.file_name)
				}
				append(&msg.attachments, slot)
			}
		}
		transcript_message(job, &job.messages[i], msg, record)
		delete(msg.at_full); delete(msg.attachments)
	}
}

@(private)
transcript_pages_free :: proc(job: ^Transcript_Job) {
	for page in job.pages {marmot.timeline_page_free(page)}
	delete(job.pages)
	job.pages = nil
}

@(private)
export_stop :: proc(ui: ^Ui_State) {
	job := ui.transcript
	if job == nil {return}
	if job.worker != nil {thread.join(job.worker); thread.destroy(job.worker)}
	transcript_pages_free(job)
	for msg in job.messages {
		delete(msg.body); delete(msg.sender); delete(msg.at_full)
		if r := msg.record; r != nil {
			for field in transcript_record_strings(r) {delete(field^)}
			for tag in r.tags[:r.tags_len] {
				for value in tag.values[:tag.values_len] {delete(value)}
				delete(tag.values[:tag.values_len])
			}
			delete(r.tags[:r.tags_len]); free(r)
		}
		for att in msg.attachments {
			delete(att.name); delete(att.rejection)
			if r := att.reference; r != nil {
				for field in transcript_reference_strings(r) {delete(field^)}
				for locator in r.locators[:r.locators_len] {delete(locator.kind); delete(locator.value)}
				delete(r.locators[:r.locators_len]); free(r)
			}
		}
		delete(msg.attachments)
	}
	delete(job.messages); delete(job.bytes)
	for group in job.groups {delete(group)}
	delete(job.groups); delete(job.account); delete(job.title)
	free(job); ui.transcript = nil
}

@(private)
transcript_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Transcript_Job)(t.data)
	b := strings.builder_make(job.result_allocator)
	if job.kind == .Html {transcript_html(job, &b)} else {transcript_md(job, &b)}
	job.bytes = b.buf[:]
}
