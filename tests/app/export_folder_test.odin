package main

import "base:runtime"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import marmot "../marmot"

@(test)
folder_export_local_history :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("", "wn-history-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	previous := data_home
	data_home = dir
	defer {vault_lock(); data_home = previous}
	if !testing.expect_value(t, vault_create("synthetic"), Vault_Err.None) {return}
	client, account := test_client_reopen(t, dir, []cstring{TEST_RELAY})
	if client == nil {return}
	defer delete(account)
	defer marmot.client_free(client)
	owner := strings.clone_to_cstring(account, context.temp_allocator)
	for name, i in ([2]cstring{"Kitchen", "Pantry"}) {
		group: ^marmot.Group_Creation_Result
		if !testing.expect_value(t, marmot.create_group(client, owner, name, nil, 0, "", &group), .OK) {return}
		defer marmot.group_creation_free(group)
		sent: ^marmot.Send_Summary
		if !testing.expect_value(t, marmot.send_text(client, owner, group.group_id_hex, "local history", &sent), .OK) {return}
		defer marmot.send_summary_free(sent)
		if i == 1 {
			row: ^marmot.App_Group_Record
			if !testing.expect_value(t, marmot.set_group_archived(client, owner, group.group_id_hex, true, &row), .OK) {return}
			marmot.app_group_record_free(row)
		}
	}
	ui := Ui_State{account_ref = account, selected = -1}
	job := new(Transcript_Job)
	job.result_allocator = reload_allocator()
	ui.transcript = job
	defer export_stop(&ui)
	job.account, job.client, job.presented, job.kind = strings.clone(account), client, true, .Markdown
	job.folder = new(Folder_Export)
	job.folder.path = strings.clone(dir)
	started := time.tick_now()
	for ui.transcript != nil && time.tick_since(started) < 10*time.Second {
		export_drain(&ui, client)
		time.sleep(time.Millisecond)
	}
	if !testing.expect(t, ui.transcript == nil, ui.client_status) {return}
	files, read_err := os.read_directory_by_path(fmt.tprintf("%s/White Noise (1)", dir), -1, context.temp_allocator)
	if !testing.expect_value(t, read_err, nil) {return}
	found := 0
	for file in files {
		path := fmt.tprintf("%s/White Noise (1)/%s/chat.md", dir, file.name)
		md, e := os.read_entire_file(path, context.temp_allocator)
		testing.expect_value(t, e, nil)
		if strings.contains(string(md), "local history") {found += 1}
	}
	testing.expect_value(t, found, 2)
}

@(test)
folder_export_catalog_and_account_scope :: proc(t: ^testing.T) {
	ui := Ui_State{account_ref = "first", selected = -1, notes_primary = "notes"}
	append(&ui.notes_groups, "old", "notes")
	defer delete(ui.notes_groups)
	rows := [?]marmot.Presented_Chat_Row {
		{row = {group_id_hex = "active"}},
		{row = {group_id_hex = "old"}},
		{row = {group_id_hex = "archive", archived = true}},
		{row = {group_id_hex = "notes"}},
	}
	list := marmot.Presented_Chat_List{rows = raw_data(rows[:]), rows_len = len(rows)}
	job := new(Transcript_Job)
	job.result_allocator = reload_allocator()
	job.account = strings.clone(ui.account_ref)
	ui.transcript = job
	job.folder = new(Folder_Export)
	job.folder.list = &list
	folder_export_rows(&ui, job.folder)
	job.folder.list = nil // synthetic catalog, not owned by Marmot
	testing.expect_value(t, len(job.folder.rows), 3)
	testing.expect_value(t, job.folder.rows[1], 2)
	folder_export_chat(&ui, job, "notes", "Notes")
	testing.expect_value(t, len(job.groups), 2)
	testing.expect_value(t, job.groups[0], "old")
	ui.account_ref = "second"
	export_drain(&ui, nil)
	testing.expect(t, ui.transcript == nil)
	testing.expect_value(t, ui.selected, -1)
}

@(test)
folder_export_offline :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	home :: "/tmp/wn-folder-export-test"
	prev := data_home
	data_home = home
	defer data_home = prev
	os.remove_all(home)
	os.make_directory(home)
	defer os.remove_all(home)
	if !testing.expect_value(t, vault_create("synthetic"), Vault_Err.None) {return}
	defer vault_lock()
	os.make_directory(media_cache_dir())
	plain := transmute([]u8)string("original\x00bytes")
	sha := string(hex.encode(hash.hash_bytes(.SHA256, plain, context.temp_allocator), context.temp_allocator))
	sealed, ok := vault_seal_blob(plain, context.temp_allocator)
	testing.expect(t, ok)
	testing.expect(t, os.write_entire_file(cache_path(sha), sealed) == nil)
	ref := marmot.Media_Attachment_Reference {
		file_name = "sender/record.pdf",
		display_name = "shortened.pdf",
		plaintext_sha256 = strings.clone_to_cstring(sha, context.temp_allocator),
	}
	media := [?]marmot.Media_Attachment_Outcome {
		{body = {accepted = {0, ref}}},
		{body = {accepted = {1, ref}}},
		{body = {accepted = {2, {display_name = "missing", plaintext_sha256 = "bad"}}}},
		{tag = .REJECTED, body = {rejected = {3, {.INVALID_STRUCTURE, "bad"}}}},
	}
	records := [?]marmot.Timeline_Message_Record {
		{kind = KIND_CHAT_MESSAGE, group_id_hex = "a", sender = "alice", message_id_hex = "1",
		 plaintext = "Earlier", timeline_at = 1, media = &media[0], media_len = len(media)},
		{kind = KIND_CHAT_MESSAGE, group_id_hex = "a", sender = "alice", message_id_hex = "2",
		 plaintext = "Later", timeline_at = 2},
		{kind = KIND_CHAT_MESSAGE, group_id_hex = "a", sender = "alice", message_id_hex = "3",
		 plaintext = "Hidden", timeline_at = 3, media = &media[0], media_len = 1},
		{kind = KIND_CHAT_MESSAGE, group_id_hex = "a", sender = "alice", message_id_hex = "4",
		 plaintext = "Deleted content", deleted = true, timeline_at = 4, media = &media[0], media_len = 1},
	}
	older := marmot.Timeline_Page{messages = &records[0], messages_len = 1}
	newer := marmot.Timeline_Page{messages = &records[1], messages_len = 3}
	ui := Ui_State{account_ref = "alice", selected = -1}
	ui.hidden["3"] = true
	defer delete(ui.hidden)
	job := new(Transcript_Job)
	job.result_allocator = reload_allocator()
	ui.transcript = job
	defer export_stop(&ui)
	job.account = strings.clone("alice")
	job.kind = .Markdown
	job.folder = new(Folder_Export)
	f := job.folder
	f.path = strings.clone(home)
	folder_export_chat(&ui, job, "a", "Same")
	export_pages_snapshot(&ui, job, []^marmot.Timeline_Page{&newer, &older})
	job.reading = false
	write :: proc(job: ^Transcript_Job) -> bool {
		worker := thread.create(folder_export_worker)
		defer thread.destroy(worker)
		worker.data = job
		thread.start(worker)
		thread.join(worker)
		return !job.folder.failed
	}
	if !testing.expect(t, write(job)) {return}
	testing.expect_value(t, f.saved, 2)
	testing.expect_value(t, f.skipped, 2)
	dir := fmt.tprintf("%s/0001 Same", f.output)
	md, err := os.read_entire_file(fmt.tprintf("%s/chat.md", dir), context.temp_allocator)
	testing.expect(t, err == nil)
	testing.expect(t, strings.contains(string(md), "Earlier") && strings.index(string(md), "Earlier") < strings.index(string(md), "Later"))
	testing.expect(t, !strings.contains(string(md), "Hidden") && !strings.contains(string(md), "Deleted content"))
	for name in ([]string{"record.pdf", "record (2).pdf"}) {
		bytes, read_err := os.read_entire_file(fmt.tprintf("%s/%s", dir, name), context.temp_allocator)
		testing.expect(t, read_err == nil && string(bytes) == string(plain))
	}
	job.completed = 1
	f.hold_media = true
	testing.expect(t, write(job))
	testing.expect_value(t, f.saved, 2)
	testing.expect(t, os.exists(fmt.tprintf("%s/0002 Same/chat.md", f.output)))
	f.mode, f.hold_media = .Attachments, false
	testing.expect(t, export_write_file(home, "record.pdf", transmute([]u8)string("keep")))
	testing.expect(t, write(job))
	original, _ := os.read_entire_file(home + "/record.pdf", context.temp_allocator)
	testing.expect_value(t, string(original), "keep")
	testing.expect(t, os.exists(home + "/record (3).pdf"))
	testing.expect(t, !os.exists(home + "/chat.md"))
	testing.expect(t, os.remove(cache_path(sha)) == nil)
	testing.expect(t, write(job))
	testing.expect_value(t, f.saved, 4)
	wrong, sealed_ok := vault_seal_blob(transmute([]u8)string("other file"), context.temp_allocator)
	testing.expect(t, sealed_ok && os.write_entire_file(cache_path(sha), wrong) == nil)
	testing.expect(t, write(job))
	testing.expect_value(t, f.saved, 4)
	testing.expect_value(t, export_basename("../bad\\name:here"), "_bad_name_here")
	testing.expect_value(t, export_basename(".."), "attachment")
	testing.expect(t, os.write_entire_file(cache_path(sha), plain) == nil)
	testing.expect(t, write(job))
	testing.expect_value(t, f.saved, 4)
	sync.atomic_store(&f.cancel, true)
	testing.expect(t, !write(job))
}
