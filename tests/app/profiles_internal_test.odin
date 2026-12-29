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
	chat := Chat_Row_Ui {
		group_id   = "invite",
		pending    = true,
		avatar_url = "https://example.invalid/avatar.png",
	}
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

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:compose_profile_ownership
@(test)
compose_profile_ownership :: proc(t: ^profile_testing.T) {
	if !test_isolated() {return}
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

	client, _ := temp_test_client(t)
	if client == nil {return}
	old_client, old_ui := g_client, g_ui
	defer {g_client, g_ui = old_client, old_ui}
	ui := Ui_State {
		prefs = {link_previews = true},
	}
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
	profile_testing.expect(t, len(refresh_queue) == 0, "no account to refresh before sign-in")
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

@(test)
animated_profile_picture :: proc(t: ^profile_testing.T) {
	if !test_isolated() {return}
	context.allocator = profile_runtime.default_context().allocator
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	rl.InitWindow(32, 32, "Animated avatar")
	defer rl.CloseWindow()
	defer profile_session_clear()
	ui := Ui_State{account_ref = "local"}
	ui.prefs.motion_override = true
	g_prefs = &ui.prefs
	defer g_prefs = nil
	dir, err := os.make_directory_temp("", "wn-avatar", context.temp_allocator)
	if !profile_testing.expect(t, err == nil) {return}
	defer os.remove_all(dir)

	// One red pixel for 50 ms, then one blue pixel for 150 ms.
	data := []u8{
		'G', 'I', 'F', '8', '9', 'a', 1, 0, 1, 0, 0x80, 0, 0, 255, 0, 0, 0, 0, 255,
		0x21, 0xf9, 4, 0, 5, 0, 0, 0,
		0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x44, 1, 0,
		0x21, 0xf9, 4, 0, 15, 0, 0, 0,
		0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, 2, 2, 0x4c, 1, 0, 0x3b,
	}
	path := fmt.tprintf("%s/picture.gif", dir)
	profile_testing.expect(t, os.write_entire_file(path, data) == nil)
	draft, ok := load_pic_draft(&ui, path)
	if !profile_testing.expect(t, ok) {return}
	defer pic_draft_free(&draft)
	profile_testing.expect_value(t, draft.media_type, "image/gif")
	profile_testing.expect_value(t, string(draft.data), string(data))

	remote := Fetched_Pic{kind = .Photo, url = strings.clone("https://example.invalid/received")}
	decode_profile_photo(&remote, data)
	append(&pic_done, remote)
	drain_pics()
	local: Fetched_Pic
	decode_profile_photo(&local, draft.data)
	if !profile_testing.expect(t, local.pixels != nil) {return}
	register_photo_texture("uploaded", install_profile_photo(local))

	for url in ([]string{remote.url, "uploaded"}) {
		still := url_pic(url)
		if !profile_testing.expect(t, still != nil) {return}
		for now, i in ([]f64{10, 10.04, 10.06, 10.2, 10.22}) {
			anim_frame += 1
			frame_deadline = 20
			frame := avatar_frame(still, now)
			if !profile_testing.expect(t, frame != still && frame.tex != nil) {return}
			profile_testing.expect(t, frame_deadline > now && frame_deadline < 20)
			tex := shaped_avatar(still, "square")
			rl.DrawTextureRect(tex, 0, 0, 32, 32, {255, 255, 255, 255})
			shot := fmt.ctprintf("%s/frame.png", dir)
			rl.TakeScreenshot(shot)
			image := rl.LoadImage(shot)
			if !profile_testing.expect(t, image.data != nil) {return}
			blue := i == 2 || i == 3
			profile_testing.expect_value(t, image.data[0], blue ? u8(0) : u8(255))
			profile_testing.expect_value(t, image.data[2], blue ? u8(255) : u8(0))
			rl.UnloadImage(image)
		}
		ui.prefs.reduce_motion = true
		frame_deadline = 20
		profile_testing.expect(t, shaped_avatar(still, "circle") == still && frame_deadline == 20)
		ui.prefs.reduce_motion = false
	}
}
