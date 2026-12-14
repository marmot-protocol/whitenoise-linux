package main

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "core:thread"
import sdl "vendor:sdl3"

import marmot "../marmot"
import rl "sdlrl"

@(test)
composer_enter_saves_nonempty_edit :: proc(t: ^testing.T) {
	if !test_isolated("composer_enter_saves_nonempty_edit") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(900, 700, "Save composer edit")
	defer rl.CloseWindow()
	memory: []u8
	init_layout(&memory, 2048, {900, 700})
	defer delete(memory)
	home, err := os.make_directory_temp("", "wn-composer-save-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	settings_test_dir = home
	deployment: ^marmot.Deployment
	if !testing.expect_value(t, restore_test_deployment(&deployment), marmot.Status.OK) {return}
	defer marmot.deployment_free(deployment)
	client: ^marmot.Client
	store := vault_secret_store()
	options := marmot.Client_Options {
		store        = &store,
		relay_policy = .ALLOW_LOOPBACK,
	}
	relays := []cstring{"wss://127.0.0.1:9"}
	if !testing.expect_value(
		t,
		marmot.client_new_with_configuration(
			strings.clone_to_cstring(home, context.temp_allocator),
			raw_data(relays),
			1,
			&options,
			deployment,
			&client,
		),
		marmot.Status.OK,
	) {return}
	defer marmot.client_free(client)
	defer {
		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		delete(send_threads)
		ops_stop()
	}

	ui := Ui_State {
		account_ref = "offline-fixture",
		row_menu    = -1,
		member_menu = -1,
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "0123"})
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		clear_edit_target(&ui)
		for &pending in ui.pending {free_pending(&pending)}
		for key, draft in ui.drafts {delete(key); delete(draft)}
		delete(ui.chats); delete(ui.compose); delete(ui.pending); delete(ui.drafts)
	}
	ui.prefs.enter_inserts_newline = true
	ui.editing = strings.clone("edited-message")
	draft := draft_key(ui.account_ref, ui.chats[0].group_id)
	ui.drafts[strings.clone(draft)] = strings.clone("unsent draft before edit")
	ed_insert(&ui, &ui.compose, "revised")
	press_composer_enter(t)
	handle_chat(&ui, client)
	testing.expect_value(t, string(ui.compose[:]), "revised\n")
	testing.expect_value(t, ui.edit_ticket, 0)
	ed_insert(&ui, &ui.compose, "second line")

	shortcut :: sdl.KMOD_LGUI when ODIN_OS == .Darwin else sdl.KMOD_LCTRL
	press_composer_enter(t, shortcut, .KP_ENTER)
	handle_chat(&ui, client, enter_owner = capture_composer_enter(&ui))
	testing.expect_value(t, len(ui.pending), 0)
	if !testing.expect(t, ui.edit_ticket != 0 && len(send_threads) == 1) {return}
	thread.join(send_threads[0])
	if !testing.expect_value(t, len(ops_done), 1) {return}
	result := ops_done[0]
	testing.expect_value(t, result.op, Msg_Op.Edit)
	testing.expect_value(t, result.target, "edited-message")
	testing.expect_value(t, result.group, "0123")
	testing.expect_value(t, result.content, "revised\nsecond line")

	// A second Save was pressed before the successful acknowledgment drained.
	press_composer_enter(t, shortcut, .KP_ENTER)
	owner := capture_composer_enter(&ui)
	delete(ops_done[0].err)
	ops_done[0].err = ""
	drain_ops(&ui, nil)
	if !testing.expect_value(t, ui.editing, "") {return}
	if !testing.expect_value(t, string(ui.compose[:]), "unsent draft before edit") {return}
	handle_chat(&ui, client, enter_owner = owner)
	testing.expect_value(t, len(ui.pending), 0)
	testing.expect_value(t, string(ui.compose[:]), "unsent draft before edit")
}
