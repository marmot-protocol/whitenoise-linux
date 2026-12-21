package main

import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"

import marmot "../marmot"

@(test)
transcript_owns_loaded_window :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	old_page := timeline_page
	defer {timeline_page = old_page}
	body := strings.clone("First <body> & text")
	values := []cstring{"subject", "original"}
	tags := []marmot.Message_Tag{{raw_data(values), uint(len(values))}}
	records := []marmot.Timeline_Message_Record {
		{
			message_id_hex = "first",
			group_id_hex = "group",
			plaintext = strings.clone_to_cstring("raw original"),
			tags = raw_data(tags),
			tags_len = 1,
		},
	}
	page := marmot.Timeline_Page {
		messages     = raw_data(records),
		messages_len = 1,
	}
	timeline_page = &page
	ui := Ui_State {
		account_ref = "account",
		selected    = 0,
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "group", title = "Title"})
	append(
		&ui.messages,
		Msg_Ui{group = "group", id = "first", body = body, sender = "Alice", at_full = "now"},
	)
	append(
		&ui.messages[0].attachments,
		Att_Slot{name = "missing.png"},
		Att_Slot{name = "file.pdf"},
		Att_Slot{state = .Rejected, rejection = "Invalid attachment."},
	)
	defer {delete(ui.messages[0].attachments)
		delete(ui.messages)
		delete(ui.chats)}
	export_chat(&ui, nil, .Html)
	job := ui.transcript
	defer export_stop(&ui)
	// export_chat snapshots the open chat's loaded window, so the timeline
	// can be freed or replaced right after it returns.
	delete(body); delete(records[0].plaintext)
	ui.messages[0].body = "Replacement"
	records[0].plaintext = "replacement raw"
	values[1] = "replacement tag"
	job.worker = thread.create(transcript_worker)
	job.worker.data = job
	thread.start(job.worker)
	thread.join(job.worker)
	html := string(job.bytes)
	testing.expect(t, strings.contains(html, "First &lt;body&gt; &amp; text"))
	testing.expect(t, strings.contains(html, "raw original"))
	testing.expect(t, strings.contains(html, "original"))
	testing.expect(t, !strings.contains(html, "replacement"))
	testing.expect(t, strings.contains(html, "missing.png (image unavailable)"))
	testing.expect(t, strings.contains(html, "file.pdf"))
	testing.expect(t, strings.contains(html, "Invalid attachment."))
	testing.expect_value(t, sync.atomic_load(&job.completed), 1)
	// A repeated request cannot replace work or its destination.
	export_chat(&ui, nil, .Markdown)
	testing.expect(t, ui.transcript == job)
}

@(test)
held_chat_markdown_exports_the_loaded_window :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	old_page := timeline_page
	defer {timeline_page = old_page}
	record := marmot.Timeline_Message_Record {
		group_id_hex   = "group",
		message_id_hex = "old",
		kind           = 9,
		plaintext      = "From the older page",
	}
	page := marmot.Timeline_Page {
		messages       = &record,
		messages_len   = 1,
		has_more_after = true,
	}
	timeline_page = &page
	ui := Ui_State {
		account_ref = "account",
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "group", departed = true})
	defer {export_stop(&ui); delete(ui.chats)}
	export_chat(&ui, nil, .Html)
	testing.expect(t, ui.transcript == nil, "Do not start image inlining for a held chat")
	export_chat(&ui, nil, .Markdown)
	if !testing.expect(t, ui.transcript != nil) {return}
	b := strings.builder_make(context.temp_allocator)
	transcript_md(ui.transcript, &b)
	testing.expect(t, strings.contains(strings.to_string(b), "From the older page"))
}

@(test)
transcript_discards_changed_account :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	ui := Ui_State {
		account_ref = "old",
		selected    = 0,
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "group", title = "Title"})
	defer delete(ui.chats)
	export_chat(&ui, nil, .Html)
	job := ui.transcript
	job.worker = thread.create(transcript_worker)
	job.worker.data = job
	thread.start(job.worker)
	thread.join(job.worker)
	ui.account_ref = "new"
	export_drain(&ui, nil)
	testing.expect(t, ui.transcript == nil)
}

@(test)
notes_transcript_merges_cold_sources :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	ui := Ui_State {
		account_ref   = "account",
		selected      = 0,
		notes_primary = "primary",
	}
	old_ui := g_ui
	g_ui = &ui
	ui.nicknames["account"] = "Alice"
	defer {g_ui = old_ui; delete(ui.nicknames)}
	append(&ui.chats, Chat_Row_Ui{group_id = "other", title = "Other"})
	append(&ui.chats, Chat_Row_Ui{group_id = "primary", title = "Notes to self"})
	append(&ui.notes_groups, "primary", "legacy")
	defer {delete(ui.notes_groups); delete(ui.chats)}
	media := [?]marmot.Media_Attachment_Outcome {
		{body = {accepted = {0, {file_name = "sender/last.pdf", display_name = "last.pdf"}}}},
		{body = {accepted = {0, {file_name = "sender/middle.pdf", display_name = "middle.pdf"}}}},
	}
	records := [?]marmot.Timeline_Message_Record {
		{
			kind = KIND_CHAT_MESSAGE,
			message_id_hex = "first",
			group_id_hex = "primary",
			sender = "account",
			plaintext = "First note",
			timeline_at = 1,
		},
		{
			kind = KIND_CHAT_MESSAGE,
			message_id_hex = "shared",
			group_id_hex = "primary",
			sender = "account",
			plaintext = "Last note",
			timeline_at = 3,
			media = &media[0],
			media_len = 1,
		},
		{
			kind = KIND_CHAT_MESSAGE,
			message_id_hex = "shared",
			group_id_hex = "legacy",
			sender = "account",
			plaintext = "Middle note",
			timeline_at = 2,
			media = &media[1],
			media_len = 1,
		},
	}
	primary := marmot.Timeline_Page {
		messages     = &records[0],
		messages_len = 2,
	}
	legacy := marmot.Timeline_Page {
		messages     = &records[2],
		messages_len = 1,
	}
	export_chat(&ui, nil, .Html, 1)
	job := ui.transcript
	defer export_stop(&ui)
	pages := make([]^marmot.Timeline_Page, len(job.groups), context.temp_allocator)
	for &page, i in pages {
		group := job.groups[i]
		if group == "primary" {page = &primary}
		if group == "legacy" {page = &legacy}
		if !testing.expect(t, page != nil) {return}
	}
	export_pages_snapshot(&ui, job, pages)
	job.worker = thread.create(transcript_worker)
	job.worker.data = job
	thread.start(job.worker)
	thread.join(job.worker)
	html := string(job.bytes)
	first, middle, last :=
		strings.index(html, "First note"),
		strings.index(html, "Middle note"),
		strings.index(html, "Last note")
	if !testing.expect(t, 0 <= first && first < middle && middle < last) {return}
	testing.expect(t, strings.contains(html[middle:last], "middle.pdf"))
	testing.expect(
		t,
		strings.contains(html[middle:last], `&quot;group_id_hex&quot;: &quot;legacy&quot;`),
	)
	testing.expect(t, strings.contains(html[last:], "last.pdf"))
	testing.expect(
		t,
		strings.contains(html[last:], `&quot;group_id_hex&quot;: &quot;primary&quot;`),
	)
}

@(test)
notes_transcript_keeps_loaded_records_scoped :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	records := [?]marmot.Timeline_Message_Record {
		{message_id_hex = "shared", group_id_hex = "primary", plaintext = "primary raw"},
		{message_id_hex = "shared", group_id_hex = "legacy", plaintext = "legacy raw"},
	}
	page := marmot.Timeline_Page {
		messages     = &records[0],
		messages_len = len(records),
	}
	old_page := timeline_page
	timeline_page = &page
	defer {timeline_page = old_page}
	ui := Ui_State {
		account_ref   = "account",
		selected      = 0,
		notes_primary = "primary",
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "primary", title = "Notes to self"})
	append(&ui.notes_groups, "primary", "legacy")
	append(
		&ui.messages,
		Msg_Ui{group = "legacy", id = "shared", body = "Legacy note", sender = "Alice"},
		Msg_Ui{group = "primary", id = "shared", body = "Primary note", sender = "Alice"},
	)
	defer {delete(ui.messages); delete(ui.notes_groups); delete(ui.chats)}
	export_chat(&ui, nil, .Html)
	job := ui.transcript
	defer export_stop(&ui)
	job.worker = thread.create(transcript_worker)
	job.worker.data = job
	thread.start(job.worker)
	thread.join(job.worker)
	html := string(job.bytes)
	legacy, primary := strings.index(html, "Legacy note"), strings.index(html, "Primary note")
	if !testing.expect(t, 0 <= legacy && legacy < primary) {return}
	groups := [2]string {
		`&quot;group_id_hex&quot;: &quot;legacy&quot;`,
		`&quot;group_id_hex&quot;: &quot;primary&quot;`,
	}
	raw := [2]string{"legacy raw", "primary raw"}
	for row, i in ([2]string{html[legacy:primary], html[primary:]}) {
		testing.expect(t, strings.contains(row, groups[i]) && strings.contains(row, raw[i]))
		testing.expect(t, strings.contains(row, `&quot;message_id_hex&quot;: &quot;shared&quot;`))
	}
}
