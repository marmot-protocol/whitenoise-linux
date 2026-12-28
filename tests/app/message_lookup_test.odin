package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"

import marmot "../marmot"

@(test)
message_history_reads_original_by_id :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("/tmp", "wn-message-lookup-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	old_home := data_home
	data_home = dir
	defer {vault_lock(); data_home = old_home}
	if !testing.expect_value(t, vault_create("test"), Vault_Err.None) {return}
	client, account := test_client_reopen(t, dir, []cstring{TEST_RELAY})
	if client == nil {return}
	defer {marmot.client_free(client); delete(account)}
	owner := strings.clone_to_cstring(account, context.temp_allocator)
	created: ^marmot.Group_Creation_Result
	status := marmot.create_group(client, owner, "Lookup", nil, 0, "", &created)
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	defer marmot.group_creation_free(created)
	ids: [2]cstring
	for text, i in ([2]cstring{"original", "neighbor"}) {
		sent: ^marmot.Send_Summary
		status = marmot.send_text(client, owner, created.group_id_hex, text, &sent)
		if !testing.expect(t, status == .OK, marmot.last_error()) {return}
		defer marmot.send_summary_free(sent)
		if !testing.expect_value(t, sent.message_ids_len, 1) {return}
		ids[i] = strings.clone_to_cstring(string(sent.message_ids[0]), context.temp_allocator)
	}
	edited: ^marmot.Send_Summary
	status = marmot.edit_message(client, owner, created.group_id_hex, ids[0], "edited", &edited)
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	marmot.send_summary_free(edited)

	previous := ops_done
	ops_done = {}
	defer {
		for &done in ops_done {
			for page in done.history {marmot.edit_history_free(page)}
			delete(done.history); delete(done.content); delete(done.err)
		}
		delete(ops_done)
		ops_done = previous
	}
	job := new(Op_Job)
	job^ = {
		op      = .History,
		client  = client,
		account = strings.clone_to_cstring(account),
		group   = strings.clone_to_cstring(string(created.group_id_hex)),
		target  = strings.clone_to_cstring(string(ids[0])),
	}
	worker := thread.Thread {
		data = job,
	}
	op_worker(&worker)
	if !testing.expect_value(t, len(ops_done), 1) {return}
	testing.expect_value(t, ops_done[0].err, "")
	testing.expect(t, ops_done[0].has_original && ops_done[0].original_at > 0)
	testing.expect_value(t, ops_done[0].content, "original")

	record: ^marmot.App_Message_Record
	status = marmot.message_by_id(client, owner, "ab", ids[0], &record)
	testing.expect_value(t, status, marmot.Status.OK)
	testing.expect(t, record == nil, "another group must not resolve the id")
	artwork: ^marmot.Attachment_Entry
	status = marmot.reaction_attachment(client, owner, created.group_id_hex, ids[0], &artwork)
	testing.expect_value(t, status, marmot.Status.OK)
	testing.expect(t, artwork == nil)

	files := new(Group_Files_Job)
	files.client = client
	files.account = strings.clone_to_cstring(account)
	files.groups = make([]cstring, 1)
	files.groups[0] = strings.clone_to_cstring(string(created.group_id_hex))
	old_files := group_files_job
	group_files_job = files
	defer group_files_job = old_files
	files_worker := thread.Thread {
		data = files,
	}
	group_files_worker(&files_worker)
	testing.expect_value(t, files.err, "")
	testing.expect_value(t, len(files.pages), 1)
	testing.expect_value(t, len(files.files), 0)
	group_files_stop()
}
