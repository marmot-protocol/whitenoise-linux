package main

import profile_runtime "base:runtime"
import profile_mem "core:mem"
import profile_testing "core:testing"

@(test)
pending_invite_holds_public_avatar :: proc(t: ^profile_testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = context.temp_allocator
	old_queue, old_requested := pic_queue, pic_requested
	pic_queue, pic_requested = {}, {}
	defer {pic_queue, pic_requested = old_queue, old_requested}
	chat := Chat_Row_Ui{group_id = "invite", pending = true, avatar_url = "https://example.invalid/avatar.png"}
	_ = chat_pic(chat)
	profile_testing.expect_value(t, len(pic_queue), 0)
	chat.pending = false
	chat.departed = true
	_ = chat_pic(chat)
	profile_testing.expect_value(t, len(pic_queue), 0)
	chat.departed = false
	_ = chat_pic(chat)
	if profile_testing.expect_value(t, len(pic_queue), 1) {
		profile_testing.expect_value(t, pic_queue[0], chat.avatar_url)
	}
}

// SDL_VIDEODRIVER=dummy tests/odin.sh app -define:ODIN_TEST_NAMES=compose_profile_ownership
@(test)
compose_profile_ownership :: proc(t: ^profile_testing.T) {
	if #config(ODIN_TEST_NAMES, "") != "compose_profile_ownership" {return}
	context.allocator = profile_runtime.default_context().allocator
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	rl.InitWindow(1200, 800, "Profile ownership regression")
	defer rl.CloseWindow()
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {1200, 800})
	defer delete(memory)
	defer wrap_clear()

	dir, err := os.make_directory_temp("/tmp", "wn-profile-ownership-*", context.temp_allocator)
	if !profile_testing.expect_value(t, err, nil) {return}
	defer os.remove_all(dir)
	deployment: ^marmot.Deployment
	if !profile_testing.expect_value(
		t,
		marmot.deployment_white_noise(&deployment),
		marmot.Status.OK,
	) {return}
	defer marmot.deployment_free(deployment)
	client: ^marmot.Client
	store := vault_secret_store()
	if !profile_testing.expect_value(
		t,
		marmot.client_new_with_secret_store(
			strings.clone_to_cstring(dir, context.temp_allocator),
			nil,
			0,
			&store,
			deployment,
			&client,
		),
		marmot.Status.OK,
	) {return}
	defer marmot.client_free(client)
	old_client, old_ui := g_client, g_ui
	defer {g_client, g_ui = old_client, old_ui}
	ui: Ui_State
	g_client, g_ui = client, &ui

	token := "@npub1klkk3vrzme455yh9rl2jshq7rc8dpegj3ndf82c3ks2sk40dxt7qulx3vt"
	id := mention_hex(token)
	profile_testing.expect_value(t, len(id), 64)
	// Glyph and rail-animation caches outlive the profile allocation tracker.
	rl.MeasureTextLine(FONT_TITLE, BODY_FS, fmt.tprintf("@%s", profile_fallback(id)), 0)
	compose_wrap_w()

	track: profile_mem.Tracking_Allocator
	profile_mem.tracking_allocator_init(&track, context.allocator)
	defer profile_mem.tracking_allocator_destroy(&track)
	track.bad_free_callback = profile_mem.tracking_allocator_bad_free_callback_add_to_array
	context.allocator = profile_mem.tracking_allocator(&track)

	compose_lines(token)
	profile_testing.expect(
		t,
		profile_pending_ids[id],
		"measuring an unseen mention queues its profile",
	)
	drain_refresh(client, &ui)
	deadline := time.tick_now()
	for profile_batch != nil && time.duration_seconds(time.tick_since(deadline)) < 5 {
		time.sleep(time.Millisecond)
		drain_refresh(client, &ui)
	}
	profile_testing.expect(t, profile_batch == nil, "profile read completes")
	profile_testing.expect(t, !profile_pending_ids[id], "completed profile leaves the pending set")
	profile_reads_stop()
	profile_session_clear()
	for key in refresh_asked {delete(key)}
	delete(refresh_asked); refresh_asked = nil
	for key in refresh_queue {delete(key)}
	delete(refresh_queue); refresh_queue = {}
	delete(profile_cache); profile_cache = nil
	delete(profile_order); profile_order = {}
	profile_checked = -1
	profile_cursor = 0
	refresh_stopping = false
	refresh_client = nil
	profile_testing.expect_value(t, len(track.bad_free_array), 0)
	profile_testing.expect_value(t, len(track.allocation_map), 0)
}
