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
import "nendo"
import rl "sdlrl"

import marmot "../marmot"

// Run alone with SDL_VIDEODRIVER=dummy and
// -define:ODIN_TEST_NAMES=test_emoji_save_dispatch (SDL/nendo process globals).
@(test)
test_emoji_save_dispatch :: proc(t: ^testing.T) {
	if !test_isolated("test_emoji_save_dispatch") {return}
	context.allocator = runtime.default_context().allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	rl.InitWindow(1024, 700, "Emoji save dispatch")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes(); apply_theme(0, 0); set_locale("en")
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}
	scanned := custom_emoji_scanned
	custom_emoji_scanned = true
	defer {custom_emoji_scanned = scanned; forced_release = false; kb_focus = ""}
	ui := Ui_State {
		page          = .Settings,
		audit_scanned = true,
	}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; settings_stop(&ui); delete(ui.emoji_staged)
		delete(ui.emoji_name)}
	settings_open(&ui, nil, .Chats, "CustomEmojiGroup")
	for keyboard in ([]bool{false, true}) {
		for row in ([]struct {
				path, name: string,
			}{{"/staged/!!!.png", ""}, {"/staged/😀🎉.png", ""}, {"/staged/!!!.png", "!!!"}}) {
			stage_emoji(&ui, row.path)
			testing.expect_value(t, len(ui.emoji_name), 0)
			append(&ui.emoji_name, ..transmute([]u8)row.name)
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			for attempt in 0 ..< 2 {
				if attempt == 1 {
					// BannerClose clears only banner in the real frame loop.
					ui.banner = ""
					banner_tick(&ui)
					testing.expect_value(t, ui.banner, "")
				}
				for _ in 0 ..< 3 {settings_test_frame(&ui)}
				if keyboard {
					rl.PushKey(.ENTER, true)
					settings_fields(&ui)
					rl.PushKey(.ENTER, false)
					rl.WindowShouldClose()
				} else {
					button := nendo.element(nendo.id("EmojiSave"))
					if !testing.expect(t, button.found) {return}
					box := button.rect
					nendo.set_pointer({box.x + box.width / 2, box.y + box.height / 2}, .Up)
					if !testing.expect(t, nendo.pointer_over(nendo.id("EmojiSave"))) {return}
					forced_release = true
					handle_settings(&ui, nil)
					forced_release = false
				}
				banner_tick(&ui)
				testing.expect_value(
					t,
					ui.banner,
					tr(
						"Couldn't save your emoji. Include at least one ASCII letter, digit, underscore, or hyphen in the name.",
					),
				)
				testing.expect_value(t, ui.banner_kind, Status_Kind.Error)
				testing.expect_value(t, ui.emoji_staged, row.path)
				testing.expect_value(t, string(ui.emoji_name[:]), row.name)
				testing.expect_value(t, ui.focus, Focus.EmojiName)
			}
		}
	}

	stage_emoji(&ui, "/staged/party.png")
	save_staged_emoji(&ui)
	defer emoji_sets_stop(&ui)
	settings_test_frame(&ui)
	testing.expect(
		t,
		nendo.element(nendo.id("EmojiSaveBusy", 0)).found,
		"save needs visible progress before drain",
	)
	cancel_staged_emoji(&ui)
	settings_test_frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("EmojiSaveBusy", 0)).found)
}

// Rejected names keep the upload editable and explain how to recover.
@(test)
test_save_staged_emoji_empty_shortcode :: proc(t: ^testing.T) {
	for name in ([]string{"!!!", " \t\n", "😀🎉", "", "é日本語"}) {
		ui := Ui_State {
			emoji_staged = strings.clone("staged-image.png"),
			focus        = .EmojiName,
		}
		append(&ui.emoji_name, ..transmute([]u8)name)
		save_staged_emoji(&ui)
		testing.expect_value(
			t,
			ui.client_status,
			tr(
				"Couldn't save your emoji. Include at least one ASCII letter, digit, underscore, or hyphen in the name.",
			),
		)
		testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)
		banner_tick(&ui)
		testing.expect_value(t, ui.banner, ui.client_status)
		testing.expect_value(t, ui.banner_kind, Status_Kind.Error)
		testing.expect_value(t, ui.emoji_staged, "staged-image.png")
		testing.expect_value(t, string(ui.emoji_name[:]), name)
		testing.expect_value(t, ui.focus, Focus.EmojiName)
		delete(ui.emoji_staged)
		delete(ui.emoji_name)
	}
}

@(private)
test_emoji_save_drain :: proc(ui: ^Ui_State) {
	if job := ui.emoji_save; job != nil {
		for job.phase != .Done {emoji_save_advance(ui, .Publish, wait = true)}
		emoji_save_finish(ui)
	}
}

@(private = "file")
test_gemoji_join :: proc() {
	for worker in send_threads {thread.join(worker); thread.destroy(worker)}
	clear(&send_threads)
}

// Saving a usable name still normalizes case, maps hyphens, and drops other bytes.
@(test)
test_save_staged_emoji_sanitization :: proc(t: ^testing.T) {
	if !test_isolated("test_save_staged_emoji_sanitization") {return}
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home, err := os.make_directory_temp("", "wn-emoji-save-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	previous := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	if !testing.expect_value(t, os.set_env("XDG_CONFIG_HOME", home), nil) {return}
	defer {
		if previous ==
		   "" {os.unset_env("XDG_CONFIG_HOME")} else {os.set_env("XDG_CONFIG_HOME", previous)}
	}
	if !testing.expect_value(
		t,
		os.make_directory(fmt.tprintf("%s/whitenoise", home)),
		nil,
	) {return}
	saved_names := custom_emoji_names
	saved_sources := emoji_sources
	saved_scanned := custom_emoji_scanned
	custom_emoji_names = nil
	emoji_sources = nil
	defer {
		for name in custom_emoji_names {delete(name)}
		delete(custom_emoji_names)
		emoji_sources_clear()
		custom_emoji_names = saved_names
		emoji_sources = saved_sources
		custom_emoji_scanned = saved_scanned
	}
	source := fmt.tprintf("%s/source.png", home)
	if !testing.expect_value(t, os.write_entire_file(source, BUILTIN_EMOJI[0].png), nil) {return}
	for row in ([]struct {
			name, code: string,
		}{{"Party-01_OK!😀", "party_01_ok"}, {"-", "_"}, {"_", "_"}, {"AZ09", "az09"}}) {
		ui := Ui_State {
			emoji_staged = strings.clone(source),
			focus        = .EmojiName,
		}
		append(&ui.emoji_name, ..transmute([]u8)row.name)
		save_staged_emoji(&ui)
		test_emoji_save_drain(&ui)
		data, read_err := os.read_entire_file(
			fmt.tprintf("%s/%s.png", emoji_dir(), row.code),
			context.temp_allocator,
		)
		testing.expect_value(t, read_err, nil)
		testing.expect_value(t, string(data), string(BUILTIN_EMOJI[0].png))
		testing.expect_value(t, ui.emoji_staged, "")
		testing.expect_value(t, len(ui.emoji_name), 0)
		testing.expect_value(t, ui.focus, Focus.Compose)
		testing.expect_value(t, ui.client_status, "")
		delete(ui.emoji_name)
	}
}

@(test)
test_save_staged_emoji_replacement :: proc(t: ^testing.T) {
	if !test_isolated("test_save_staged_emoji_replacement") {return}
	context.allocator = runtime.default_context().allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	rl.InitWindow(640, 128, "Custom emoji replacement")
	defer rl.CloseWindow()
	home, err := os.make_directory_temp("", "wn-emoji-replace-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	previous := settings_test_dir
	settings_test_dir = home
	defer {settings_test_dir = previous}
	directory := emoji_dir()
	if !testing.expect_value(t, os.make_directory_all(directory), nil) {return}
	png_path := fmt.tprintf("%s/party.png", directory)
	gif_path := fmt.tprintf("%s/party.gif", directory)
	other_path := fmt.tprintf("%s/party_other.png", directory)
	source := fmt.tprintf("%s/party.gif", home)
	png := BUILTIN_EMOJI[0].png
	gif := transmute([]u8)string(
		"GIF89a\x01\x00\x01\x00\x80\x00\x00\x00\x00\x00\xff\xff\xff!\xf9\x04\x00\x00\x00\x00\x00,\x00\x00\x00\x00\x01\x00\x01\x00\x00\x02\x02\x44\x01\x00;",
	)
	if !testing.expect_value(t, os.write_entire_file(png_path, png), nil) ||
	   !testing.expect_value(t, os.write_entire_file(other_path, png), nil) ||
	   !testing.expect_value(t, os.write_entire_file(source, gif), nil) {return}
	custom_emoji_scan()
	ui: Ui_State
	previous_ui := g_ui
	g_ui = &ui
	defer {g_ui = previous_ui}
	defer {
		test_gemoji_join()
		gemoji_stop()
		gemoji_clear(&ui)
		delete(ui.gemoji)
		emoji_sets_stop(&ui)
		delete(ui.emoji_staged); delete(ui.emoji_name)
		session_textures_clear(&custom_emoji_textures)
		for name in custom_emoji_names {delete(name)}
		delete(custom_emoji_names)
		emoji_sources_clear()
	}
	old := custom_tex_by_code("party")
	other := custom_tex_by_code("party_other")
	settings_emoji_tick(&ui)
	emoji_preview_finish(.Publish)
	if !testing.expect(t, old != nil && old.width == 128) {return}

	// An occupied destination must leave the existing image and draft intact.
	stage_emoji(&ui, source)
	if !testing.expect_value(t, os.make_directory(gif_path), nil) {return}
	save_staged_emoji(&ui)
	test_emoji_save_drain(&ui)
	testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)
	testing.expect_value(t, ui.emoji_staged, source)
	testing.expect_value(t, custom_tex_by_code("party"), old)
	kept_name, kept := emoji_payload("party")
	defer {delete(kept_name); delete(kept)}
	testing.expect_value(t, string(kept), string(png))
	if !testing.expect_value(t, os.remove(gif_path), nil) {return}

	if !testing.expect_value(t, os.write_entire_file(source, []u8{0}), nil) {return}
	save_staged_emoji(&ui)
	test_emoji_save_drain(&ui)
	testing.expect_value(
		t,
		ui.client_status,
		tr("Couldn't save your emoji. Choose a valid image and try again."),
	)
	testing.expect_value(t, ui.emoji_staged, source)
	testing.expect_value(t, emoji_file_for("party"), "party.png")
	testing.expect(t, !os.exists(gif_path))

	file, open_err := os.open(source, {.Write})
	if !testing.expect_value(t, open_err, nil) {return}
	truncate_err := os.truncate(file, EMOJI_SAVE_INPUT_MAX + 1)
	os.close(file)
	if !testing.expect_value(t, truncate_err, nil) {return}
	save_staged_emoji(&ui)
	test_emoji_save_drain(&ui)
	testing.expect_value(
		t,
		ui.client_status,
		tr("Couldn't save your emoji. Choose an image no larger than 128 MiB and try again."),
	)
	testing.expect_value(t, ui.emoji_staged, source)
	testing.expect_value(t, custom_tex_by_code("party"), old)

	if !testing.expect_value(t, os.write_entire_file(source, gif), nil) {return}
	save_staged_emoji(&ui)
	cancel_staged_emoji(&ui)
	stage_emoji(&ui, other_path)
	test_emoji_save_drain(&ui)
	testing.expect_value(t, ui.emoji_staged, other_path)
	testing.expect_value(t, emoji_file_for("party"), "party.png")
	testing.expect(t, !os.exists(gif_path), "a canceled save must not publish")
	stage_emoji(&ui, source)

	alias := fmt.tprintf("%s/party", directory)
	if !testing.expect_value(t, os.write_entire_file(alias, png), nil) {return}
	custom_emoji_scan()
	_ = custom_tex_by_code("party")
	// Clean up a copy on disk even if it appeared after the last scan.
	unscanned := fmt.tprintf("%s/party.jpg", directory)
	if !testing.expect_value(t, os.write_entire_file(unscanned, png), nil) {return}
	gemoji_add(&ui, ":party:")
	save_staged_emoji(&ui)
	if !testing.expect(t, ui.emoji_save != nil) {return}
	emoji_save_advance(&ui, .Publish, wait = true)
	if !testing.expect(t, ui.emoji_save.phase == .Stage) {return}
	if !testing.expect(t, os.exists(alias), "a group render still owns the old path") {return}
	test_gemoji_join()
	gemoji_drain(&ui)
	testing.expect(t, len(ui.gemoji_pic.data) != 0)
	gemoji_clear(&ui)

	// Disk commit removes the old paths before the frame takes the result.
	emoji_save_advance(&ui, .Publish, wait = true)
	if !testing.expect(t, ui.emoji_save.phase == .Publish) {return}
	thread.join(ui.emoji_save.worker)
	testing.expect(t, !os.exists(alias))
	in_flight_name, in_flight_bytes := emoji_payload("party")
	defer {delete(in_flight_name); delete(in_flight_bytes)}
	testing.expect_value(t, in_flight_name, "party")
	testing.expect_value(t, string(in_flight_bytes), string(png))

	gemoji_add(&ui, ":party:")
	test_gemoji_join()
	gemoji_drain(&ui)
	testing.expect_value(t, len(ui.gemoji), 1)
	testing.expect(t, gemoji_rendering() && len(ui.gemoji_pic.data) == 0)
	test_emoji_save_drain(&ui)
	gemoji_drain(&ui)
	test_gemoji_join()
	gemoji_drain(&ui)
	testing.expect_value(t, len(ui.gemoji), 1)
	testing.expect(t, len(ui.gemoji_pic.data) != 0)
	gemoji_clear(&ui)
	testing.expect_value(t, ui.emoji_staged, "")
	testing.expect(t, !os.exists(png_path) && !os.exists(alias) && !os.exists(unscanned))
	testing.expect_value(t, custom_tex_by_code("party_other"), other)
	name, bytes := emoji_payload("party")
	defer {delete(name); delete(bytes)}
	testing.expect_value(t, name, "party.gif")
	testing.expect_value(t, string(bytes), string(gif))
	matches, _ := picker_custom("party")
	exact := 0
	for match in matches {
		if match.code != "party" {continue}
		exact += 1
		if testing.expect(t, int(match.slot) < len(custom_emoji_names)) {
			testing.expect_value(t, custom_emoji_names[match.slot], "party.gif")
		}
	}
	testing.expect_value(t, exact, 1)
	replacement := custom_tex_by_code("party")
	settings_emoji_tick(&ui)
	emoji_preview_finish(.Publish)
	_, stale_cached := custom_emoji_textures["party"]
	testing.expect(t, !stale_cached, "a queued decode must not cache the retired file")
	if !testing.expect(t, replacement != nil && replacement.width == 1) {return}

	updated := strings.clone(string(gif), context.temp_allocator)
	updated_gif := transmute([]u8)updated
	updated_gif[6] = 2 // Logical screen width.
	if !testing.expect_value(t, os.write_entire_file(source, updated_gif), nil) {return}
	stage_emoji(&ui, source)
	save_staged_emoji(&ui)
	// Closing the app waits for an accepted save without restarting previews.
	emoji_sets_stop(&ui)
	testing.expect_value(t, ui.emoji_staged, "")
	replacement = custom_tex_by_code("party")
	settings_emoji_tick(&ui)
	emoji_preview_finish(.Publish)
	testing.expect(t, replacement != nil && replacement.width == 2)

	// The catalog still points at a file that disappeared before staging.
	if !testing.expect_value(t, os.remove(gif_path), nil) {return}
	stage_emoji(&ui, source)
	save_staged_emoji(&ui)
	if !testing.expect(t, emoji_save_advance(&ui, .Publish, wait = true)) {return}
	thread.join(ui.emoji_save.worker)
	testing.expect(t, os.exists(gif_path))
	missing_name, missing := emoji_payload("party")
	defer {delete(missing_name); delete(missing)}
	testing.expect(t, missing == nil, "a missing snapshot must not send the new file early")
	test_emoji_save_drain(&ui)
}

@(test)
builtin_emoji_payloads :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	expected := [13]struct {
		code, sha256: string,
	} {
		{"marmot", "e787c7deee497eb439c4515607cc8e04043a3f5ac6dc32a6d667a3d3dcfd0c82"},
		{"wn", "af8ffecb318167d4f5ebfc020ce9aba86cb7222f60a64067750e86ec61d539a2"},
		{"marmot_classic", "2eb14069ef98a307e8cde88e85f73c34aeaa191e8a033a125f41909c9368991e"},
		{"marmot_wave", "733a03c928f7fa1040a8d25306c00cdc41532eea3b1446adaa514cd9fd603284"},
		{"marmot_yes", "e91d12edd023ed6af2ec0df44a8526d8d2c1f28ab2d34d7af43728a013200bdf"},
		{"marmot_laugh", "ea7b4f760778396a63b0935653fe6ee37a5a31243b959553a90879adaac9dc61"},
		{"marmot_love", "096ee61fd705e6b6616cf5ef2f2b94f45252e91e8f94aca597b19e4d6a4daeff"},
		{"marmot_party", "9eb8e1bfc64dd96a1a873df837e77f77e4c8ea33a0c0c14e1f2e5dfec1c2c0bd"},
		{"marmot_fire", "00047e800a0a6386b628d0043e9b66cf88cbe0cf597f70e409f02e8caa6f53a1"},
		{"marmot_wow", "906c4ad53f92691fea2c06efb509adad9b48caac74a217d91761bcb6ef961bdb"},
		{"marmot_smirk", "9573a1d7a97f13c68f47294db74ef6f29a65f401d485c6f3359d40f61ab1778e"},
		{"marmot_cry", "51e57e230b8510a9b548b852ed1871dab1d88995a496d9924e08010b87c5a27d"},
		{"marmot_angry", "93b03b1590585c11b0d5036150483d92dece1012c1382a17bdeabaae0c6762a1"},
	}
	for item in expected {
		name, bytes := emoji_payload(item.code)
		defer {delete(name); delete(bytes)}
		testing.expect_value(t, name, fmt.tprintf("%s.png", item.code))
		digest := hash.hash_bytes(.SHA256, bytes, context.temp_allocator)
		testing.expect_value(t, string(hex.encode(digest, context.temp_allocator)), item.sha256)
	}
}

// Decode the builtin emoji the way the frame loop does: hand out the
// textures, then run the preview worker until every one is filled.
builtin_emoji_wait :: proc() {
	ui: Ui_State
	for {
		pending := false
		for b in BUILTIN_EMOJI {
			if emoji_unfilled(builtin_tex_by_code(b.code)) {pending = true}
		}
		if !pending {return}
		settings_emoji_tick(&ui)
		emoji_preview_finish(.Publish)
	}
}

// A stored :code: is known from the first layout without being decoded
// there. Its art lands from the preview worker into the texture the
// layout already holds, and a bad file falls back to text.
@(test)
custom_emoji_decodes_later :: proc(t: ^testing.T) {
	if !test_isolated("custom_emoji_decodes_later") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(640, 128, "Custom emoji decode")
	defer rl.CloseWindow()
	home, err := os.make_directory_temp("", "wn-emoji-decode-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	config_root :: "HOME" when ODIN_OS == .Darwin else "XDG_CONFIG_HOME"
	if !testing.expect_value(t, os.set_env(config_root, home), nil) {return}
	directory := emoji_dir()
	if !testing.expect_value(t, os.make_directory_all(directory), nil) {return}
	party_path := fmt.tprintf("%s/party.png", directory)
	if !testing.expect_value(
		t,
		os.write_entire_file(party_path, BUILTIN_EMOJI[0].png),
		nil,
	) {return}
	broken_path := fmt.tprintf("%s/broken.png", directory)
	if !testing.expect_value(t, os.write_entire_file(broken_path, []u8{0}), nil) {return}
	custom_emoji_scan()
	defer {
		emoji_preview_finish(.Discard)
		session_textures_clear(&custom_emoji_textures)
		for name in custom_emoji_names {delete(name)}
		delete(custom_emoji_names)
		emoji_sources_clear()
	}

	party := custom_tex_by_code("party")
	testing.expect(t, emoji_unfilled(party), "the layout must not decode the file")
	testing.expect(t, emoji_unfilled(custom_tex_by_code("broken")))
	_, inline := shortcode_at(":party:", 0)
	testing.expect_value(t, inline, party)

	ui: Ui_State
	for _ in 0 ..< 100 {
		if !emoji_unfilled(custom_tex_by_code("party")) &&
		   !emoji_unfilled(custom_tex_by_code("broken")) {break}
		settings_emoji_tick(&ui)
		emoji_preview_finish(.Publish)
	}
	testing.expect_value(t, custom_tex_by_code("party"), party)
	testing.expect_value(t, party.width, i32(128))
	_, broken := shortcode_at(":broken:", 0)
	testing.expect(t, broken == nil, "a bad file renders as text")
}

@(test)
test_inline_custom_emoji :: proc(t: ^testing.T) {
	if !test_isolated("test_inline_custom_emoji") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(640, 128, "Inline custom emoji")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes(); apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 2048, {640, 128})
	defer delete(memory)

	// A received image can use the same name as a bundled emoji.
	classic := BUILTIN_EMOJI[2].png // marmot_classic
	image := rl.LoadImageFromMemory(".png", raw_data(classic), i32(len(classic)))
	received := rl.LoadTextureFromImage(image)
	rl.UnloadImage(image)
	if !testing.expect(t, received.tex != nil) {return}
	defer rl.UnloadTexture(received)
	defer {
		delete(remote_emoji_tex)
		remote_emoji_tex = nil
		for &tex in builtin_emoji_tex {
			if tex != nil {rl.UnloadTexture(tex^); free(tex); tex = nil}
		}
	}
	builtin_emoji_wait()
	text := strings.builder_make(context.temp_allocator)
	for asset in BUILTIN_EMOJI {
		remote_emoji_tex[asset.code] = &received
		fmt.sbprintf(&text, ":%s:", asset.code)
	}
	remote_emoji_tex["received_emoji"] = &received
	strings.write_string(&text, ":received_emoji: :undefined_emoji:")

	nendo.begin()
	body_line(42, strings.to_string(text), 16, TEXT)
	commands := nendo.end(0)
	images := 0
	unknown_visible := false
	for cmd in commands {
		if cmd.kind == .Text && strings.contains(cmd.text.text, ":undefined_emoji:") {
			unknown_visible = true
		}
		if cmd.kind != .Image {continue}
		expected :=
			images < len(BUILTIN_EMOJI) ? builtin_tex_by_code(BUILTIN_EMOJI[images].code) : &received
		testing.expect(t, expected != nil && expected.tex != nil)
		testing.expect_value(t, cmd.image.image, rawptr(expected))
		images += 1
	}
	testing.expect_value(t, images, len(BUILTIN_EMOJI) + 1)
	testing.expect(t, unknown_visible)
	if path := os.get_env("WN_INLINE_EMOJI_CAPTURE", context.temp_allocator); path != "" {
		rl.BeginDrawing()
		render_nendo(commands)
		rl.TakeScreenshot(strings.clone_to_cstring(path, context.temp_allocator))
		rl.EndDrawing()
	}
}

// A body's shortcodes are found once each; unknown codes are skipped.
@(test)
test_emoji_codes_in :: proc(t: ^testing.T) {
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	append(&custom_emoji_names, "party.png", "cat.gif")
	defer clear(&custom_emoji_names)

	// custom_tex_by_code loads real files, so drive the pure half:
	// emoji_file_for is what gates a code onto the wire.
	testing.expect_value(t, emoji_file_for("party"), "party.png")
	testing.expect_value(t, emoji_file_for("cat"), "cat.gif")
	testing.expect_value(t, emoji_file_for("nope"), "")
}

// A NIP-30 emoji tag claims the attachment whose locator is its url,
// with the set address it names; other attachments, malformed tags and
// malformed addresses stay ordinary.
@(test)
test_emoji_tag_code :: proc(t: ^testing.T) {
	SET :: "30030:79c2cae114ea28a981e7559b4fe7854a473521a8d22a66bbab9fa248eb820ff6:blobcats"
	party := [4]cstring{"emoji", "party", "https://b.example/aa", SET}
	short := [2]cstring{"emoji", "cat"}
	other := [3]cstring{"t", "cat", "https://b.example/bb"}
	loose := [4]cstring{"emoji", "dog", "https://b.example/cc", "30030:not-hex:dogs"}
	tags := [4]marmot.Message_Tag {
		{raw_data(party[:]), 4},
		{raw_data(short[:]), 2},
		{raw_data(other[:]), 3},
		{raw_data(loose[:]), 4},
	}

	loc_a := [2]marmot.Media_Locator {
		{"blossom", "https://mirror.example/aa"},
		{"blossom", "https://b.example/aa"},
	}
	loc_b := [1]marmot.Media_Locator{{"blossom", "https://b.example/bb"}}
	loc_c := [1]marmot.Media_Locator{{"blossom", "https://b.example/cc"}}
	ref_a := marmot.Media_Attachment_Reference {
		locators     = raw_data(loc_a[:]),
		locators_len = 2,
	}
	ref_b := marmot.Media_Attachment_Reference {
		locators     = raw_data(loc_b[:]),
		locators_len = 1,
	}
	ref_c := marmot.Media_Attachment_Reference {
		locators     = raw_data(loc_c[:]),
		locators_len = 1,
	}

	code, set := emoji_tag_code(tags[:], &ref_a)
	testing.expect_value(t, code, "party")
	testing.expect_value(t, set, SET)
	code, set = emoji_tag_code(tags[:], &ref_b)
	testing.expect_value(t, code, "")
	code, set = emoji_tag_code(tags[:], &ref_c)
	testing.expect_value(t, code, "dog")
	testing.expect_value(t, set, "")
	// The address is kept only while an naddr can carry its d tag.
	author := SET[len("30030:"):][:64]
	fits := fmt.tprintf("30030:%s:%s", author, strings.repeat("d", 255, context.temp_allocator))
	testing.expect(t, emoji_set_address_ok(fits), "a 255-byte d tag is addressable")
	testing.expect(t, !emoji_set_address_ok(fmt.tprintf("%sd", fits)), "a 256-byte d tag is not")
}

// Standalone custom emoji detection and sizing rules.
@(test)
test_standalone_custom_emoji_rules :: proc(t: ^testing.T) {
	if !test_isolated("test_standalone_custom_emoji_rules") {return}
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	saved_scale := UI_SCALE
	saved_remote := remote_emoji_tex
	UI_SCALE = 1
	remote_emoji_tex = nil
	defer {
		delete(remote_emoji_tex)
		remote_emoji_tex = saved_remote
		UI_SCALE = saved_scale
	}

	party_tex := rl.Texture2D {
		width  = 128,
		height = 128,
	}
	wave_tex := rl.Texture2D {
		width  = 256,
		height = 128,
	}
	tall_tex := rl.Texture2D {
		width  = 128,
		height = 256,
	}
	remote_emoji_tex["party"] = &party_tex
	remote_emoji_tex["wave"] = &wave_tex

	// Lone resolvable shortcode enlarges in Jumbo, stays inline in Inline.
	testing.expect_value(t, standalone_custom_emoji(":party:"), &party_tex)
	testing.expect_value(t, standalone_custom_emoji("  :wave:\n"), &wave_tex)
	testing.expect_value(t, body_tile_size(":party:", 14, .Jumbo), jumbo_emoji_size())
	testing.expect_value(t, body_tile_size("  :wave:\n", 14, .Jumbo), jumbo_emoji_size())
	testing.expect_value(t, body_tile_size(":party:", 14, .Inline), f32(18))

	// Text, multiple custom emoji, or unresolved shortcodes stay inline.
	for text in ([]string{":unknown:", ":party: hi", "hi :party:", ":party::party:", ":party: :wave:", "party", "::", "", "   "}) {
		testing.expect_value(t, standalone_custom_emoji(text), nil)
		testing.expect_value(t, body_tile_size(text, 14, .Jumbo), f32(18))
	}

	// Literal inline code and markdown links never enlarge.
	code_font := [1]u8{FONT_MONO | TEXT_CODE}
	code_fonts := strings.repeat(string(code_font[:]), len(":party:"), context.temp_allocator)
	testing.expect_value(t, standalone_custom_emoji(":party:", code_fonts), nil)
	testing.expect_value(t, body_tile_size(":party:", 14, .Jumbo, code_fonts), f32(18))

	links := [1]Inline_Link{{start = 0, end = len(":party:"), url = "https://example.com"}}
	testing.expect_value(t, standalone_custom_emoji(":party:", "", links[:]), nil)
	testing.expect_value(t, body_tile_size(":party:", 14, .Jumbo, "", links[:]), f32(18))

	// Aspect ratio stays bounded by tile_px on both axes.
	w_sq, r_sq := emoji_tile_w(&party_tex, 128)
	testing.expect_value(t, w_sq, f32(128))
	testing.expect_value(t, r_sq, f32(1))
	w_wide, r_wide := emoji_tile_w(&wave_tex, 128)
	testing.expect_value(t, w_wide, f32(128))
	testing.expect_value(t, r_wide, f32(2))
	w_tall, r_tall := emoji_tile_w(&tall_tex, 128)
	testing.expect_value(t, w_tall, f32(64))
	testing.expect_value(t, r_tall, f32(0.5))
}

// Run alone with SDL_VIDEODRIVER=dummy and
// -define:ODIN_TEST_NAMES=test_standalone_custom_emoji.
@(test)
test_standalone_custom_emoji :: proc(t: ^testing.T) {
	if !test_isolated("test_standalone_custom_emoji") {return}
	context.allocator = runtime.default_context().allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	rl.InitWindow(1024, 700, "Standalone custom emoji")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	BODY_FS = 14
	init_fonts()
	load_themes(); apply_theme(0, 0); set_locale("en")
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 65536, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}

	ui := Ui_State{}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	g_ui, g_prefs = &ui, &ui.prefs
	defer {
		g_ui, g_prefs = nil, nil
		wrap_clear()
		delete(sel_lines); sel_lines = nil
		delete(remote_emoji_tex); remote_emoji_tex = nil
		for &tex in builtin_emoji_tex {
			if tex != nil {rl.UnloadTexture(tex^); free(tex); tex = nil}
		}
	}

	// Build a 256x128 non-square remote custom emoji texture.
	pixels := make([]u8, 256 * 128 * 4, context.temp_allocator)
	for i := 0; i < len(pixels); i += 4 {
		pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3] = 200, 120, 40, 255
	}
	wide_tex := rl.LoadTextureFromImage(
		rl.Image{data = raw_data(pixels), width = 256, height = 128},
	)
	if !testing.expect(t, wide_tex.tex != nil) {return}
	defer rl.UnloadTexture(wide_tex)
	remote_emoji_tex["wide_marmot"] = &wide_tex

	first_image_box :: proc(
		commands: []nendo.Render_Command,
		target: rawptr,
	) -> (
		nendo.Rect,
		bool,
	) {
		for cmd in commands {
			if cmd.kind == .Image && cmd.image.image == target {
				return cmd.rect, true
			}
		}
		return {}, false
	}

	builtin_emoji_wait()
	marmot_tex := builtin_tex_by_code("marmot")
	if !testing.expect(t, marmot_tex != nil) {return}
	inline_px := f32(BODY_FS) + 4

	// 1. Standalone builtin custom emoji with a NIP-30 .Emoji attachment slot enlarges.
	solo_msg := Msg_Ui {
		id     = "m1",
		sender = "Alice",
		body   = ":marmot:",
	}
	append(&solo_msg.blocks, Md_Block_Ui{kind = .Para, text = ":marmot:"})
	append(
		&solo_msg.attachments,
		Att_Slot{name = "marmot.png", key = "abc", kind = .Emoji, state = .Ready},
	)
	defer {delete(solo_msg.blocks); delete(solo_msg.attachments)}

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(1, solo_msg)
	}
	cmds := nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, f32(128))
		testing.expect_value(t, box.height, f32(128))
	}

	// 2. Non-square standalone custom emoji preserves aspect ratio within 128x128.
	wide_msg := Msg_Ui {
		id     = "m2",
		sender = "Alice",
		body   = "  :wide_marmot:\n",
	}
	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(2, wide_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(&wide_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, f32(128))
		testing.expect_value(t, box.height, f32(64))
	}

	// 3. Inline with text stays normal size.
	text_msg := Msg_Ui {
		id     = "m3",
		sender = "Alice",
		body   = "hello :marmot:",
	}
	append(&text_msg.blocks, Md_Block_Ui{kind = .Para, text = "hello :marmot:"})
	defer delete(text_msg.blocks)

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(3, text_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	// 4. Two custom emoji stay normal inline size.
	pair_msg := Msg_Ui {
		id     = "m4",
		sender = "Alice",
		body   = ":marmot: :marmot:",
	}
	append(&pair_msg.blocks, Md_Block_Ui{kind = .Para, text = ":marmot: :marmot:"})
	defer delete(pair_msg.blocks)

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(4, pair_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	// 5. Custom emoji paired with a non-emoji attachment, quote, multi-block, or poll stays inline.
	att_msg := Msg_Ui {
		id     = "m5",
		sender = "Alice",
		body   = ":marmot:",
	}
	append(&att_msg.blocks, Md_Block_Ui{kind = .Para, text = ":marmot:"})
	append(
		&att_msg.attachments,
		Att_Slot{name = "photo.png", key = "img", kind = .Image, state = .Ready, view = &wide_tex},
	)
	defer {delete(att_msg.blocks); delete(att_msg.attachments)}

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(5, att_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	quote_msg := Msg_Ui {
		id     = "m6",
		sender = "Alice",
		body   = "> :marmot:",
	}
	append(&quote_msg.blocks, Md_Block_Ui{kind = .Quote, text = ":marmot:"})
	defer delete(quote_msg.blocks)

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(6, quote_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	multi_msg := Msg_Ui {
		id     = "m7",
		sender = "Alice",
		body   = ":marmot:\n\nhi",
	}
	append(&multi_msg.blocks, Md_Block_Ui{kind = .Para, text = ":marmot:"})
	append(&multi_msg.blocks, Md_Block_Ui{kind = .Para, text = "hi"})
	defer delete(multi_msg.blocks)

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(7, multi_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	poll_msg := Msg_Ui {
		id     = "m8",
		sender = "Alice",
		body   = ":marmot:",
	}
	append(&poll_msg.blocks, Md_Block_Ui{kind = .Para, text = ":marmot:"})
	append(&poll_msg.poll_opts, Poll_Opt_Ui{id = "a", label = "Yes"})
	defer {delete(poll_msg.blocks); delete(poll_msg.poll_opts)}

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		message_row(8, poll_msg)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	// 6. Pending send with only custom emoji enlarges immediately; with a file stays inline.
	solo_pending := Pending_Send {
		sender = "Alice",
		body   = ":marmot:\n\n\n\n\n\n",
	}
	append(&solo_pending.atts, Pending_Att{name = "marmot.png", emoji = "marmot"})
	defer delete(solo_pending.atts)

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		pending_row(1, &ui, solo_pending)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, f32(128))
		testing.expect_value(t, box.height, f32(128))
	}

	file_pending := Pending_Send {
		sender = "Alice",
		body   = ":marmot:",
	}
	append(&file_pending.atts, Pending_Att{name = "photo.png", tex = &wide_tex})
	defer delete(file_pending.atts)

	nendo.begin()
	if nendo.box(nendo.id("Timeline"))({direction = .Column, width = nendo.fixed(640)}) {
		pending_row(2, &ui, file_pending)
	}
	cmds = nendo.end(0)
	if box, ok := first_image_box(cmds, rawptr(marmot_tex)); testing.expect(t, ok) {
		testing.expect_value(t, box.width, inline_px)
		testing.expect_value(t, box.height, inline_px)
	}

	label :: ":marmot::marmot::marmot:"
	text :: label + " :marmot:"
	url :: "https://example.invalid/:marmot:/x"
	width: f32 : 110
	link := [1]Inline_Link{{start = 0, end = len(label), url = url}}
	wrap_clear()
	nendo.set_pointer({1000, 690}, .Up)
	for fixture in ([]struct {
			body, shown: string,
			links:       []Inline_Link,
			images:      int,
		}{{text, "", nil, 4}, {text, label, link[:], 1}, {text, "", nil, 4}, {text, label, link[:], 1}, {url + " :marmot:", url, nil, 1}}) {
		clear(&sel_lines)
		nendo.begin()
		body := nendo.id("EmojiLinkBody")
		if nendo.box(body)({direction = .Column, width = nendo.fixed(width)}) {
			body_text(9, fixture.body, BODY_FS, TEXT, true, width, links = fixture.links)
		}
		cmds = nendo.end(0)
		box := nendo.element(body).rect
		right := box.x + box.width + 0.1
		shown := strings.builder_make(context.temp_allocator)
		images := 0
		for cmd in cmds {
			if cmd.kind == .Text && cmd.text.color == ACCENT {
				data := cmd.text
				w := rl.MeasureTextLine(data.font, data.size, data.text, f32(data.spacing)).x
				testing.expect(t, cmd.rect.x + w <= right)
				if strings.to_string(shown) == "" && testing.expect(t, len(sel_lines) > 0) {
					line := sel_lines[0]
					x := cmd.rect.x - nendo.element(nendo.id("BodyLine", line.id)).rect.x
					x += rl.MeasureTextLine(data.font, data.size, data.text[:1], 0).x
					off := hit_plain(
						line.text,
						x,
						line.size,
						line.tile_px,
						line.fonts,
						line.mode,
						line.labels,
						line.start,
					)
					testing.expect_value(t, off, 1)
				}
				strings.write_string(&shown, data.text)
			}
			if cmd.kind == .Image && cmd.image.image == rawptr(marmot_tex) {
				images += 1
				testing.expect_value(t, cmd.rect.width, inline_px)
				testing.expect(t, cmd.rect.x + cmd.rect.width <= right)
			}
		}
		testing.expect_value(t, strings.to_string(shown), fixture.shown)
		testing.expect_value(t, images, fixture.images)
	}

	// 7. HiDPI scaling and narrow (single-pane) cap match standalone Unicode emoji.
	UI_SCALE = 1.5
	testing.expect_value(t, body_tile_size(":marmot:", BODY_FS, .Jumbo), f32(EMOJI_SIDE) / 1.5)
	UI_SCALE = 1
	rl.SetWindowSize(480, 700)
	testing.expect(t, single_pane())
	testing.expect_value(t, body_tile_size(":marmot:", BODY_FS, .Jumbo), f32(64))

	// 8. Selection hit-testing treats a standalone custom emoji as one whole atom.
	testing.expect_value(t, hit_plain(":marmot:", 20, BODY_FS, 128), 0)
	testing.expect_value(t, hit_plain(":marmot:", 96, BODY_FS, 128), len(":marmot:"))

	joined :: ":marmot:\u200Dx"
	cut := rune_fit(joined, 0, len(joined), inline_px + 2, BODY_FS, tile_px = inline_px)
	testing.expect_value(t, cut, len(":marmot:"))
	testing.expect_value(t, hit_plain(joined, inline_px + 2, BODY_FS, inline_px), len(":marmot:"))
}
