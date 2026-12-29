package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import rl "sdlrl"

@(test)
delete_local_copy_dispatch :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("", "wn-delete-local-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	previous := data_home
	data_home, settings_test_dir = dir, dir
	defer {vault_lock(); data_home, settings_test_dir = previous, ""}
	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	client, account := test_client_reopen(t, dir, []cstring{TEST_RELAY})
	if client == nil {return}
	defer delete(account)
	defer marmot.client_free(client)
	owner := strings.clone_to_cstring(account, context.temp_allocator)
	created: ^marmot.Group_Creation_Result
	status := marmot.create_group(client, owner, "Offline group", nil, 0, "", &created)
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	defer marmot.group_creation_free(created)
	id := string(created.group_id_hex)
	before: ^marmot.Presented_Chat_List
	status = marmot.presented_chat_list(client, owner, true, &before)
	if !testing.expect(t, status == .OK && before != nil, marmot.last_error()) {return}
	defer marmot.presented_chat_list_free(before)
	if !testing.expect(t, before.rows_len == 1) {return}
	testing.expect_value(t, string(before.rows[0].row.group_id_hex), id)

	ui := Ui_State{account_ref = account, selected = 0}
	append(&ui.chats, chat_clone({group_id = "open", title = "Other chat"}))
	append(&ui.archived, chat_clone({group_id = id, title = "Offline group", archived = true}))
	defer {chats_replace(&ui.chats, {}); chats_replace(&ui.archived, {}); chats_collect()}
	defer {delete(ui.confirm.arg); delete(ui.confirm.name); delete(ui.confirm.account)}
	ui.drafts[strings.clone(draft_key(account, id))] = strings.clone("Local draft")
	defer delete(ui.drafts)

	ask_delete_local_copy(&ui, ui.archived[0])
	ui.account_ref = "different"
	run_confirm(&ui, client)
	ui.account_ref = account
	testing.expect_value(t, len(account_jobs), 0)
	ask_delete_local_copy(&ui, ui.archived[0])
	ui.archived[0].pending = true
	run_confirm(&ui, client)
	testing.expect_value(t, len(account_jobs), 0)
	testing.expect_value(t, ui.drafts[draft_key(account, id)], "Local draft")

	ui.archived[0].pending = false
	ask_delete_local_copy(&ui, ui.archived[0])
	rl.PushKey(.ENTER, true)
	handle_confirm(&ui, client)
	rl.PushKey(.ENTER, false)
	testing.expect_value(t, ui.confirm.kind, Confirm_Kind.None)
	if !testing.expect_value(t, len(account_jobs), 1) {return}
	job := account_jobs[0]
	testing.expect_value(t, job.kind, Account_Operation.Delete_Conversation)
	testing.expect(t, job.local_history_only)
	testing.expect_value(t, job.group, id)
	testing.expect(t, !can_delete_local_copy(&ui, ui.archived[0]))
	testing.expect_value(t, len(ui.undo_actions), 0)
	account_job_drain(&ui)
	thread.join(job.worker)
	testing.expect_value(t, job.error, "")
	account_job_drain(&ui)
	testing.expect_value(t, len(ui.archived), 0)
	testing.expect_value(t, len(ui.drafts), 0)
	testing.expect_value(t, ui.chats[ui.selected].group_id, "open")

	after: ^marmot.Presented_Chat_List
	status = marmot.presented_chat_list(client, owner, true, &after)
	if !testing.expect(t, status == .OK && after != nil, marmot.last_error()) {return}
	defer marmot.presented_chat_list_free(after)
	testing.expect(t, after.rows_len == 0)
}
