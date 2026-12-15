package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"

@(private)
notes_test_apply :: proc(
	t: ^testing.T,
	ui: ^Ui_State,
	source: []marmot.Presented_Chat_Row,
	archived := false,
	shared := "",
	incomplete := false,
) {
	rows := marmot.Presented_Chat_List {
		rows     = raw_data(source),
		rows_len = uint(len(source)),
	}
	job := Chat_List_Work {
		account          = "mine",
		rows             = &rows,
		include_archived = archived,
	}
	for &row in source {
		id := string(row.row.group_id_hex)
		members := make([]string, id == "shared" || id == shared ? 2 : 1)
		members[0] = strings.clone("mine")
		if len(members) == 2 {members[1] = strings.clone("other account")}
		job.members[strings.clone(id)] = members
	}
	chat_list_snapshot(&job, ui)
	defer {
		for id in job.notes_known {delete(id)}
		delete(job.notes_known)
		delete(job.notes_rows)
		delete(job.notes_shared)
		notes_probes_free(&job.notes_probes)
		chat_members_free(&job.members)
	}
	job.notes_rows, job.notes_complete = notes_find(&job, &rows)
	testing.expect(t, job.notes_complete)
	job.notes_complete &&= !incomplete
	chat_list_apply(ui, &job)
}

@(test)
notes_converges_on_arrival_and_preserves_draft :: proc(t: ^testing.T) {
	if !test_isolated("notes_converges_on_arrival_and_preserves_draft") {return}
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	ui := Ui_State {
		account_ref = "mine",
		selected    = -1,
		row_menu    = -1,
		page        = .Chats,
	}
	defer {
		notes_clear(&ui)
		notes_probes_free(&ui.notes_probes)
		jump_clear(&ui)
		for id in ui.prefs.notes_known {delete(id)}
		delete(ui.prefs.notes_known)
		for id in ui.prefs.pinned {delete(id)}
		delete(ui.prefs.pinned)
		delete(ui.prefs.notes_group); delete(ui.prefs.last_chat)
		for chat in ui.chats {chat_free(chat)}
		for chat in ui.archived {chat_free(chat)}
		delete(ui.chats); delete(ui.archived)
		chats_collect()
		chat_members_free(&ui.chat_members); chat_members_free(&ui.archive_members)
		settings_discard_private(nil, ui.drafts, {})
		delete(ui.compose); delete(ui.filter_hits)
	}
	title := marmot.Presentation_Text {
		tag = .Literal,
	}
	title.body.literal = NOTES_TITLE
	first := marmot.Presented_Chat_Row {
		row = {group_id_hex = "z-local", group_name = "Renamed", conversation_created_at = 1},
		presentation = {title = title},
	}
	first.presentation.title.body.literal = "Renamed"
	ui.prefs.notes_group = strings.clone("z-local")
	notes_test_apply(t, &ui, []marmot.Presented_Chat_Row{first}, incomplete = true)
	testing.expect(t, !select_by_id(&ui, nil, "z-local"))
	notes_test_apply(t, &ui, []marmot.Presented_Chat_Row{first})
	if !testing.expect(t, select_by_id(&ui, nil, "z-local")) {return}
	ed_set(&ui, &ui.compose, "A draft from this device")

	remote := marmot.Presented_Chat_Row {
		row = {group_id_hex = "a-linked", group_name = NOTES_TITLE, conversation_created_at = 50},
		presentation = {title = title},
	}
	shared := remote
	shared.row.group_id_hex = "shared"
	first.row.activity_sort_at = 200
	first.row.archived = true
	notes_test_apply(t, &ui, []marmot.Presented_Chat_Row{shared, first, remote}, archived = true)
	if !testing.expect_value(t, len(ui.chats), 2) {return}
	if !testing.expect(t, ui.selected >= 0) {return}
	row := ui.chats[ui.selected]
	testing.expect_value(t, row.group_id, "a-linked")
	testing.expect_value(t, row.activity_at, u64(200))
	testing.expect_value(t, string(ui.compose[:]), "A draft from this device")
	testing.expect_value(t, len(notes_sources(&ui)), 2)
	testing.expect_value(t, len(ui.archived), 0)
	testing.expect_value(t, ui.chats[1 - ui.selected].group_id, "shared")
	gs_jump(&ui, nil, "z-local", "a-note-from-the-old-chat")
	testing.expect_value(t, ui.chats[ui.selected].group_id, "a-linked")
	testing.expect_value(t, ui.jump_id, "a-note-from-the-old-chat")
	jump_clear(&ui)
	third := remote
	third.row.group_id_hex = "zz-synced"
	ui.drafts[strings.clone(draft_key(ui.account_ref, "zz-synced"))] = strings.clone(
		"A draft from another copy",
	)
	notes_test_apply(t, &ui, []marmot.Presented_Chat_Row{third, first, remote, shared})
	if !testing.expect(t, ui.selected >= 0) {return}
	testing.expect_value(t, ui.chats[ui.selected].group_id, "a-linked")
	merged_draft :: "A draft from another copy\n\nA draft from this device"
	testing.expect_value(t, string(ui.compose[:]), merged_draft)
	notes_test_apply(t, &ui, []marmot.Presented_Chat_Row{first}, incomplete = true)
	testing.expect_value(t, ui.notes_primary, "a-linked")
	testing.expect_value(t, ui.selected, -1)
	testing.expect(t, !select_by_id(&ui, nil, "z-local"))
	remote.row.archived = true
	notes_test_apply(t, &ui, []marmot.Presented_Chat_Row{first, remote, shared}, archived = true)
	if !testing.expect_value(t, len(ui.archived), 1) {return}
	testing.expect_value(t, ui.archived[0].group_id, "a-linked")
	if !testing.expect(t, select_by_id(&ui, nil, "z-local")) {return}
	testing.expect(t, ui.chats[ui.selected].search_only)
	testing.expect_value(t, len(notes_sources(&ui)), 2)

	if !testing.expect(t, select_by_id(&ui, nil, "shared")) {return}
	remote.row.archived = false
	notes_test_apply(
		t,
		&ui,
		[]marmot.Presented_Chat_Row{first, remote, shared},
		shared = "a-linked",
	)
	if !testing.expect(t, !notes_have_group(&ui, "a-linked")) {return}
	testing.expect_value(t, ui.drafts[draft_key(ui.account_ref, "a-linked")], "")
	if !testing.expect(t, select_by_id(&ui, nil, "a-linked")) {return}
	testing.expect_value(t, string(ui.compose[:]), "")
	if !testing.expect(t, select_by_id(&ui, nil, "z-local")) {return}
	testing.expect_value(t, string(ui.compose[:]), merged_draft)
}

@(test)
notes_open_adopts_existing_native_groups :: proc(t: ^testing.T) {
	if !test_isolated("notes_open_adopts_existing_native_groups") {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("", "wn-notes-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	previous_home := data_home
	data_home = dir
	defer {vault_lock(); data_home = previous_home}
	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	deployment: ^marmot.Deployment
	if !testing.expect_value(t, restore_test_deployment(&deployment), marmot.Status.OK) {return}
	defer marmot.deployment_free(deployment)
	client: ^marmot.Client
	relays := []cstring{"wss://127.0.0.1:9"}
	store := vault_secret_store()
	options := marmot.Client_Options {
		store        = &store,
		relay_policy = .ALLOW_LOOPBACK,
	}
	status := marmot.client_new_with_configuration(
		strings.clone_to_cstring(dir, context.temp_allocator),
		raw_data(relays),
		1,
		&options,
		deployment,
		&client,
	)
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	defer marmot.client_free(client)
	identity: rawptr
	status = restore_test_identity(client, raw_data(relays), 1, nil, 0, nil, 0, &identity)
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	defer restore_test_identity_free(identity)
	account := (^marmot.Account_Summary)(identity).label
	fresh := Account_Job {
		client = client,
		chat_list = {client = client, account = strings.clone_to_cstring(string(account))},
	}
	defer {chat_list_free(&fresh.chat_list); delete(fresh.error); delete(fresh.result)}
	notes_create_or_open(&fresh)
	if !testing.expect(t, fresh.error == "" && fresh.result != "", fresh.error) {return}
	created: ^marmot.Group_Creation_Result
	status = marmot.create_group(client, account, NOTES_TITLE, nil, 0, "", &created)
	if !testing.expect(t, status == .OK && created != nil, marmot.last_error()) {return}
	defer marmot.group_creation_free(created)
	other := string(created.group_id_hex)
	result: ^marmot.Send_Summary
	status = marmot.update_group_profile(
		client,
		account,
		created.group_id_hex,
		"Notebook",
		nil,
		&result,
	)
	if result != nil {marmot.send_summary_free(result)}
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	job := Account_Job {
		client = client,
		chat_list = {client = client, account = strings.clone_to_cstring(string(account))},
	}
	defer {chat_list_free(&job.chat_list); delete(job.error); delete(job.result)}
	notes_create_or_open(&job)
	if !testing.expect_value(t, job.error, "") {return}
	testing.expect_value(t, job.result, "")
	if !testing.expect_value(t, len(job.chat_list.notes_rows), 2) {return}
	primary, previous := fresh.result, other
	if previous < primary {primary, previous = previous, primary}
	testing.expect_value(t, string(job.chat_list.notes_rows[0].group_id_hex), primary)
	testing.expect_value(t, string(job.chat_list.notes_rows[1].group_id_hex), previous)
}
