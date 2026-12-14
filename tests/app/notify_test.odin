// The desktop-notification gate: only a fresh incoming chat message the
// user isn't looking at, and that the chat's mode allows, gets announced,
// and only once.
// Run: ODIN_ROOT=build/odin-root tests/odin.sh app
package main

import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

@(test)
notify_gate :: proc(t: ^testing.T) {
	base := Notify_Gate {
		enabled = true,
		fresh   = true,
		kind    = KIND_CHAT_MESSAGE,
		msg_id  = "m1",
	}
	testing.expect(t, should_notify(base), "plain incoming message notifies")

	off := base; off.enabled = false
	testing.expect(t, !should_notify(off), "master toggle off")

	quiet := base; quiet.mode = .Nothing
	testing.expect(t, !should_notify(quiet), "Nothing silences ordinary messages")
	quiet.mention = true
	testing.expect(t, !should_notify(quiet), "Nothing silences mentions")

	mentions := base; mentions.mode = .Mentions
	testing.expect(t, !should_notify(mentions), "Only mentions skips ordinary messages")
	mentions.mention = true
	testing.expect(t, should_notify(mentions), "Only mentions alerts on a mention")
	mentions.focused, mentions.viewing = true, true
	testing.expect(t, !should_notify(mentions), "a mention in the open, focused chat is seen")

	all := base; all.mention = true
	testing.expect(t, should_notify(all), "All messages alerts on a mention")

	mine := base; mine.from_me = true
	testing.expect(t, !should_notify(mine), "own send")

	blocked := base; blocked.blocked = true; blocked.focused = true
	testing.expect(t, !should_notify(blocked), "sender is blocked")

	stale := base; stale.fresh = false
	testing.expect(t, !should_notify(stale), "unread count unchanged")

	edit := base; edit.kind = 1009
	testing.expect(t, !should_notify(edit), "edit is not a message")

	react := base; react.kind = 7
	testing.expect(t, !should_notify(react), "reaction is not a message")

	for kind in ([]u64{1200, KIND_AGENT_ITEM, 1202}) {
		agent := base; agent.kind = kind
		testing.expect(t, !should_notify(agent), "agent records do not trigger chat notifications")
	}

	seen := base; seen.seen_id = "m1"
	testing.expect(t, !should_notify(seen), "already notified for this id")

	open := base; open.focused = true; open.viewing = true
	testing.expect(t, !should_notify(open), "chat open and focused")

	bg := base; bg.viewing = true
	testing.expect(t, should_notify(bg), "chat open but app unfocused")

	other := base; other.focused = true
	testing.expect(t, should_notify(other), "focused on a different chat")
}

// Only mentions and All messages belong to one account and chat and
// survive a restart. MDK's mute outranks them; chats muted with the old
// local list read as Nothing until a choice replaces it.
@(test)
notify_mode_choice :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home, err := os.make_directory_temp("", "wn-notify-mode", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	old_home := settings_test_dir
	settings_test_dir = home
	defer settings_test_dir = old_home

	ui: Ui_State
	ui.prefs.zoom_pct = 100
	ui.account_ref = "alice"
	chat := Chat_Row_Ui {
		group_id = "group",
	}
	testing.expect_value(t, chat_notify_mode(&ui, chat, 0), Chat_Notify_Mode.All)
	ui.prefs.muted_ids["group"] = true
	testing.expect_value(t, chat_notify_mode(&ui, chat, 0), Chat_Notify_Mode.Nothing)

	chat_notify_mode_store(&ui, "group", .Mentions)
	testing.expect_value(t, chat_notify_mode(&ui, chat, 0), Chat_Notify_Mode.Mentions)
	timed := chat
	timed.native_muted, timed.has_muted_until, timed.muted_until = true, true, 100
	testing.expect_value(t, chat_notify_mode(&ui, timed, 99), Chat_Notify_Mode.Nothing)
	testing.expect_value(t, chat_notify_mode(&ui, timed, 100), Chat_Notify_Mode.Mentions)
	timed.has_muted_until = false
	testing.expect_value(t, chat_notify_mode(&ui, timed, 100), Chat_Notify_Mode.Nothing)

	ui.account_ref = "bob"
	testing.expect_value(t, chat_notify_mode(&ui, chat, 0), Chat_Notify_Mode.Nothing)
	// Muting records All messages, so an unmute from a linked device
	// brings alerts back instead of the legacy local mute.
	chat_notify_mode_store(&ui, "group", .Nothing)
	testing.expect_value(t, chat_notify_mode(&ui, chat, 0), Chat_Notify_Mode.All)

	loaded: Ui_State
	load_settings(&loaded, .Preferences)
	loaded.account_ref = "alice"
	testing.expect_value(t, chat_notify_mode(&loaded, chat, 0), Chat_Notify_Mode.Mentions)
	loaded.account_ref = "bob"
	testing.expect_value(t, chat_notify_mode(&loaded, chat, 0), Chat_Notify_Mode.All)
	loaded.account_ref = "carol"
	testing.expect_value(t, chat_notify_mode(&loaded, chat, 0), Chat_Notify_Mode.Nothing)
}

// Nothing writes MDK's chat mute through marmot-c and Only mentions clears
// it; both hold after the chat list is read back from MDK.
// Run alone: tests/odin.sh app -define:ODIN_TEST_NAMES=notify_mode_sync
@(test)
notify_mode_sync :: proc(t: ^testing.T) {
	if !test_isolated("notify_mode_sync") {return}
	context.allocator = runtime.default_context().allocator
	dir, err := os.make_directory_temp("", "wn-notify-sync-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	settings_test_dir = dir
	defer settings_test_dir = ""
	previous_home := data_home
	data_home = dir
	defer {vault_lock(); data_home = previous_home}
	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	deployment: ^marmot.Deployment
	if !testing.expect_value(t, restore_test_deployment(&deployment), marmot.Status.OK) {return}
	defer marmot.deployment_free(deployment)
	store := vault_secret_store()
	relays := []cstring{"wss://127.0.0.1:9"}
	options := marmot.Client_Options {
		store        = &store,
		relay_policy = .ALLOW_LOOPBACK,
	}
	root := strings.clone_to_cstring(dir, context.temp_allocator)
	client: ^marmot.Client
	open :: proc(
		t: ^testing.T,
		root: cstring,
		relays: []cstring,
		options: ^marmot.Client_Options,
		deployment: ^marmot.Deployment,
		client: ^^marmot.Client,
	) -> bool {
		status := marmot.client_new_with_configuration(
			root,
			raw_data(relays),
			uint(len(relays)),
			options,
			deployment,
			client,
		)
		return testing.expect_value(t, status, marmot.Status.OK)
	}
	if !open(t, root, relays, &options, deployment, &client) {return}
	// Never start networking; the relay is a closed loopback port.
	result: rawptr
	status := restore_test_identity(client, raw_data(relays), 1, nil, 0, nil, 0, &result)
	if !testing.expect(t, status == .OK, marmot.last_error()) {marmot.client_free(client); return}
	account := strings.clone(string((^marmot.Account_Summary)(result).label))
	defer delete(account)
	restore_test_identity_free(result)
	marmot.client_shutdown(client)
	marmot.client_free(client)
	client = nil
	if !open(t, root, relays, &options, deployment, &client) {return}
	defer marmot.client_free(client)
	created: ^marmot.Group_Creation_Result
	account_c := strings.clone_to_cstring(account, context.temp_allocator)
	status = marmot.create_group(client, account_c, "Busy group", nil, 0, "", &created)
	if !testing.expect(t, status == .OK, marmot.last_error()) {return}
	group := strings.clone(string(created.group_id_hex))
	defer delete(group)
	marmot.group_creation_free(created)

	ui := Ui_State {
		selected      = -1,
		row_menu      = -1,
		member_menu   = -1,
		audit_scanned = true,
	}
	ui.prefs = default_prefs()
	ui.prefs.zoom_pct = 100
	ui.account_ref = account
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	reload :: proc(
		t: ^testing.T,
		client: ^marmot.Client,
		ui: ^Ui_State,
		group: string,
	) -> ^Chat_Row_Ui {
		if !testing.expect(t, chat_list_now(client, ui.account_ref, ui)) {return nil}
		for &chat in ui.chats {
			if chat.group_id == group {return &chat}
		}
		testing.expect(t, false, "the new group is listed")
		return nil
	}
	chat := reload(t, client, &ui, group)
	if chat == nil {return}
	testing.expect_value(t, chat_notify_mode(&ui, chat^, notify_now_ms()), Chat_Notify_Mode.All)

	chat_notify_mode_choose(&ui, client, chat^, .Nothing)
	testing.expect_value(t, ui.client_status, "")
	testing.expect_value(
		t,
		chat_notify_mode(&ui, chat^, notify_now_ms()),
		Chat_Notify_Mode.Nothing,
	)
	if chat = reload(t, client, &ui, group); chat == nil {return}
	testing.expect(t, chat.native_muted, "MDK keeps the mute")
	testing.expect_value(
		t,
		chat_notify_mode(&ui, chat^, notify_now_ms()),
		Chat_Notify_Mode.Nothing,
	)

	chat_notify_mode_choose(&ui, client, chat^, .Mentions)
	testing.expect_value(
		t,
		chat_notify_mode(&ui, chat^, notify_now_ms()),
		Chat_Notify_Mode.Mentions,
	)
	if chat = reload(t, client, &ui, group); chat == nil {return}
	testing.expect(t, !chat.native_muted, "Only mentions clears the MDK mute")
	testing.expect_value(
		t,
		chat_notify_mode(&ui, chat^, notify_now_ms()),
		Chat_Notify_Mode.Mentions,
	)
}

@(test)
notify_mark_dedupes :: proc(t: ^testing.T) {
	notify_mark("g1", "m1")
	testing.expect_value(t, notify_seen_id("g1"), "m1")
	notify_mark("g1", "m2")
	testing.expect_value(t, notify_seen_id("g1"), "m2")
	notify_mark("g1", "")
	testing.expect_value(t, notify_seen_id("g1"), "m2")
	testing.expect_value(t, notify_seen_id("g2"), "")
}

when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
	@(test)
	notify_test_send :: proc(t: ^testing.T) {
		if !test_isolated("notify_test_send") {return}
		dir, err := os.make_directory_temp("", "wn-notify-test", context.temp_allocator)
		if !testing.expect_value(t, err, nil) {return}
		defer os.remove_all(dir)

		bin := fmt.tprintf("%s/bin", dir)
		log_path := fmt.tprintf("%s/notify.log", dir)
		if !testing.expect_value(t, os.make_directory(bin), nil) {return}

		mode := os.Permissions{.Read_User, .Write_User, .Execute_User}
		notify_script := "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$WN_NOTIFY_LOG\"\nexit \"${WN_NOTIFY_EXIT:-0}\"\n"
		fail_audio := "#!/bin/sh\necho 'audio unavailable' >&2\nexit 1\n"
		noisy_sh := "#!/bin/sh\necho 'shell stderr' >&2\nexec /bin/sh \"$@\"\n"
		if !testing.expect_value(
			   t,
			   os.write_entire_file(
				   fmt.tprintf("%s/notify-send", bin),
				   transmute([]u8)notify_script,
				   mode,
			   ),
			   nil,
		   ) ||
		   !testing.expect_value(
				   t,
				   os.write_entire_file(
					   fmt.tprintf("%s/paplay", bin),
					   transmute([]u8)fail_audio,
					   mode,
				   ),
				   nil,
			   ) ||
		   !testing.expect_value(
				   t,
				   os.write_entire_file(
					   fmt.tprintf("%s/canberra-gtk-play", bin),
					   transmute([]u8)fail_audio,
					   mode,
				   ),
				   nil,
			   ) {
			return
		}

		old_path := os.get_env("PATH", context.temp_allocator)
		os.set_env("PATH", fmt.tprintf("%s:%s", bin, old_path))
		os.set_env("WN_NOTIFY_LOG", log_path)
		defer {
			if old_path == "" {os.unset_env("PATH")} else {os.set_env("PATH", old_path)}
			os.unset_env("WN_NOTIFY_LOG")
			os.unset_env("WN_NOTIFY_EXIT")
		}

		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
		defer mem.tracking_allocator_destroy(&track)
		context.allocator = mem.tracking_allocator(&track)

		ui := Ui_State {
			prefs = {notify_desktop = true, notify_sound = true, notify_preview = true},
		}

		// Exercise spawn_cmd under a tracking allocator, both when a compound
		// background command fails and when sh itself writes to stderr.
		testing.expect(t, do_notify(&ui, "Alice", "Hello"))
		if !testing.expect_value(
			t,
			os.write_entire_file(fmt.tprintf("%s/sh", bin), transmute([]u8)noisy_sh, mode),
			nil,
		) {
			return
		}
		testing.expect(t, do_notify(&ui, "Alice", "Hello"))

		notify_test_start(&ui)
		testing.expect(t, notify_test_pending)
		testing.expect(t, !notify_test_enabled(&ui))
		for _ in 0 ..< 500 {
			notify_test_tick(&ui)
			if !notify_test_pending {break}
			time.sleep(2 * time.Millisecond)
		}
		testing.expect(t, !notify_test_pending)
		testing.expect_value(t, notify_test_result, Notify_Test_Result.Accepted)
		logged, read_err := os.read_entire_file(log_path, context.temp_allocator)
		testing.expect_value(t, read_err, nil)
		testing.expect(
			t,
			strings.contains(
				string(logged),
				"Test notification\nThis is what a message alert looks like.\n",
			),
		)

		os.set_env("WN_NOTIFY_EXIT", "1")
		notify_test_start(&ui)
		for _ in 0 ..< 500 {
			notify_test_tick(&ui)
			if !notify_test_pending {break}
			time.sleep(2 * time.Millisecond)
		}
		testing.expect(t, !notify_test_pending)
		testing.expect_value(t, notify_test_result, Notify_Test_Result.Failed)

		for worker in send_threads {thread.join(worker); thread.destroy(worker)}
		delete(send_threads)
		send_threads = {}
		notify_test_pending = false
		notify_test_result = .Idle

		testing.expect_value(t, len(track.bad_free_array), 0)
		testing.expect_value(t, len(track.allocation_map), 0)
	}
}
