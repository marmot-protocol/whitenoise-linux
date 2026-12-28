package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(test)
message_storage_released :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	for _ in 0 ..< 1000 {
		msg := Msg_Ui {
			id   = strings.clone("message"),
			body = strings.repeat("x", 1024),
		}
		cells := make([][]string, 1)
		cells[0] = make([]string, 1)
		cells[0][0] = strings.clone("cell")
		append(&msg.blocks, Md_Block_Ui{kind = .Table, cells = cells})
		opt := Poll_Opt_Ui {
			id    = strings.clone("option"),
			label = strings.clone("label"),
		}
		append(&opt.blocks, Md_Block_Ui{text = strings.clone("option paragraph")})
		append(&msg.poll_opts, opt)
		senders := make([]string, 1)
		senders[0] = strings.clone("Alice")
		append(
			&msg.reactions,
			Reaction_Ui {
				label = strings.clone("+ 1"),
				emoji = strings.clone("+"),
				count = strings.clone("1"),
				senders = senders,
			},
		)
		append(
			&msg.attachments,
			Att_Slot {
				name = strings.clone("picture.png"),
				key = strings.clone("hash"),
				kind = .Image,
				state = .Failed,
			},
			Att_Slot{name = strings.clone("next.png"), key = strings.clone("next"), kind = .Image},
		)
		message_free(msg)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
wrapped_line_cache :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	wrap_clear()
	defer wrap_clear()
	text := "first\n\n日本語\nlast"
	lines := wrapped_lines(text, 0, 14)
	testing.expect_value(t, len(lines), 4)
	testing.expect_value(t, lines[0].index, u32(0))
	testing.expect_value(t, lines[1].start, lines[1].end)
	testing.expect_value(t, lines[2].index, u32(3))
	testing.expect_value(t, text[lines[2].start:lines[2].end], "日本語")
	again := wrapped_lines(text, 0, 14)
	testing.expect(t, raw_data(lines) == raw_data(again))
	wrapped_lines(text, 120, 14)
	wrapped_lines(text, 120, 16)
	testing.expect_value(t, len(wrap_cache), 3)
}

@(test)
wrap_cache_keeps_hot_lines :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	wrap_clear()
	defer wrap_clear()
	saved_frame := anim_frame
	defer anim_frame = saved_frame

	hot := raw_data(wrapped_lines("hot", 0, 14, .Plain))
	for i in 0 ..< WRAP_CACHE_ENTRIES + 50 {
		anim_frame += 1
		wrapped_lines(fmt.tprintf("cold %d", i), 0, 14, .Plain)
		testing.expect(t, raw_data(wrapped_lines("hot", 0, 14, .Plain)) == hot)
	}
	testing.expect_value(t, len(wrap_cache), WRAP_CACHE_ENTRIES)
	testing.expect(t, !wrap_flush, "a full cache keeps its entries")
	cached :: proc(text: string) -> bool {
		for key in wrap_cache {if key.text == text {return true}}
		return false
	}
	testing.expect(t, !cached("cold 0"), "the oldest cold entry is evicted")
	testing.expect(t, cached(fmt.tprintf("cold %d", WRAP_CACHE_ENTRIES + 49)))

	wrap_clear()
	body := strings.repeat("a", WRAP_CACHE_BYTES / 3, context.temp_allocator)
	bodies: [4]string
	for &text, i in bodies {text = fmt.tprintf("%d%s", i, body)}
	anim_frame += 1
	held := wrapped_lines(bodies[0], 0, 14, .Plain)
	wrapped_lines(bodies[1], 0, 14, .Plain)
	overflow := wrapped_lines(bodies[2], 0, 14, .Plain)
	testing.expect_value(t, len(overflow), 1)
	testing.expect(t, !cached(bodies[2]), "a full frame wraps into scratch space")
	testing.expect(
		t,
		raw_data(wrapped_lines(bodies[0], 0, 14, .Plain)) == raw_data(held),
		"lines read this frame are never freed",
	)
	anim_frame += 1
	wrapped_lines(bodies[0], 0, 14, .Plain)
	wrapped_lines(bodies[3], 0, 14, .Plain)
	testing.expect(t, cached(bodies[0]) && !cached(bodies[1]) && cached(bodies[3]))
	testing.expect(t, wrap_bytes <= WRAP_CACHE_BYTES)
}

@(test)
message_reuse_guards :: proc(t: ^testing.T) {
	record := marmot.Timeline_Message_Record {
		kind        = 9,
		sender      = "alice",
		plaintext   = "hello",
		timeline_at = 1000,
	}
	msg := Msg_Ui {
		body      = "hello",
		sender    = "Alice",
		sender_id = "alice",
		at        = format_when(1000),
		at_full   = format_full(1000),
		day       = format_day(1000),
	}
	defer delete(msg.at); defer delete(msg.at_full); defer delete(msg.day)
	testing.expect(
		t,
		message_matches(msg, &record, "Alice", "", false, .NOT_APPLICABLE, .None, {}),
	)
	testing.expect(
		t,
		!message_matches(msg, &record, "Renamed", "", false, .NOT_APPLICABLE, .None, {}),
	)
	testing.expect(
		t,
		!message_matches(msg, &record, "Alice", "", true, .NOT_APPLICABLE, .None, {}),
	)
	testing.expect(t, !message_matches(msg, &record, "Alice", "", false, .DELIVERED, .None, {}))
	testing.expect(
		t,
		!message_matches(
			msg,
			&record,
			"Alice",
			"",
			false,
			.NOT_APPLICABLE,
			.None,
			{.Backup, "", ""},
		),
	)
	record.deleted = true
	testing.expect(
		t,
		!message_matches(msg, &record, "Alice", "", false, .NOT_APPLICABLE, .None, {}),
	)
	record.deleted = false
	record.reactions.by_emoji_len = 1
	testing.expect(
		t,
		!message_matches(msg, &record, "Alice", "", false, .NOT_APPLICABLE, .None, {}),
	)
	record.reactions.by_emoji_len = 0
	record.plaintext = "edited"
	testing.expect(
		t,
		!message_matches(msg, &record, "Alice", "", false, .NOT_APPLICABLE, .None, {}),
	)
}

@(test)
media_reference_owned :: proc(t: ^testing.T) {
	// media_jobs is process-global; media layout tests swap it too.
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	old_jobs, old_inflight := media_jobs, media_inflight
	media_jobs, media_inflight = {}, nil
	defer {
		for job in media_jobs {media_job_free(job)}
		delete(media_jobs); delete(media_inflight)
		media_jobs, media_inflight = old_jobs, old_inflight
	}
	locator_kind := [?]u8{'b', 'l', 'o', 's', 's', 'o', 'm', 0}
	locator := marmot.Media_Locator {
		kind  = cstring(raw_data(locator_kind[:])),
		value = "https://example.test/blob",
	}
	ref := marmot.Media_Attachment_Reference {
		locators         = &locator,
		locators_len     = 1,
		file_name        = "picture.png",
		display_name     = "picture.png",
		plaintext_sha256 = "hash",
		nonce_hex        = "nonce",
		media_type       = "image/png",
	}
	message := [?]u8{'a', 'b'}
	media_enqueue(nil, "account", "group", string(message[:]), &ref, .Image, "hash")
	media_enqueue(nil, "account", "group", "other", &ref, .Image, "hash")
	testing.expect_value(t, len(media_jobs), 1)
	job := media_jobs[0]
	testing.expect(t, job.reference.locators != ref.locators)
	testing.expect(t, rawptr(job.reference.nonce_hex) != rawptr(ref.nonce_hex))
	// Releasing a timeline page must not invalidate the queued download.
	locator_kind[0] = 'x'
	message[0] = 'x'
	testing.expect_value(t, job.msg_id, "ab")
	locator.value = "changed"
	testing.expect_value(t, string(job.reference.locators[0].kind), "blossom")
	testing.expect_value(t, string(job.reference.locators[0].value), "https://example.test/blob")
}

@(test)
performance_media :: proc(t: ^testing.T) {
	if !test_isolated(.Benchmark) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(100, 100, "Media worker regression")
	defer rl.CloseWindow()
	data_home = fmt.aprintf("/tmp/wn-media-worker-%d", time.now()._nsec)
	defer delete(data_home)
	os.make_directory(data_home)
	os.make_directory(media_cache_dir())
	defer os.remove_all(data_home)
	// Only a blob key is needed; avoid networking and password-KDF timing.
	g_vault = Vault {
		unlocked = true,
		key = {0 = 1, 1 = 2, 2 = 3},
	}
	defer g_vault = {}
	ui: Ui_State
	append(&ui.messages, Msg_Ui{id = strings.clone("one")})
	defer {message_free(ui.messages[0]); delete(ui.messages)}
	for i in 0 ..< 5 {
		key := fmt.aprintf("%064d", i)
		name := fmt.aprintf("file-%d.md", i)
		body := fmt.aprintf("# File %d\n\nWorker text.", i)
		mime: cstring = "text/plain"
		bytes := transmute([]u8)body
		if i >= 3 {
			delete(name); delete(body)
			path := i == 3 ? "emoji/noto/1f600.png" : "fonts/LiberationSans-Regular.ttf"
			read_err: os.Error
			bytes, read_err = os.read_entire_file(
				fmt.tprintf("%s/%s", res_dir(), path),
				context.allocator,
			)
			testing.expect_value(t, read_err, nil)
			body = string(bytes)
			name = strings.clone(i == 3 ? "image.png" : "font.ttf")
			mime = i == 3 ? "image/png" : "font/ttf"
		}
		sealed, ok := vault_seal_blob(bytes)
		testing.expect(t, ok)
		testing.expect(
			t,
			os.write_entire_file(fmt.tprintf("%s/%s.bin", media_cache_dir(), key), sealed) == nil,
		)
		ref := marmot.Media_Attachment_Reference {
			plaintext_sha256 = strings.clone_to_cstring(key),
			file_name        = strings.clone_to_cstring(name),
			display_name     = strings.clone_to_cstring(name, context.temp_allocator),
			media_type       = mime,
		}
		outcome := marmot.Media_Attachment_Outcome {
			body = {accepted = {u32(i), ref}},
		}
		media_attach(&ui.messages[0], nil, "account", "group", &outcome, "")
		delete(ref.plaintext_sha256); delete(ref.file_name)
		delete(key); delete(name); delete(body); delete(sealed)
	}
	testing.expect_value(t, len(media_jobs), 5)
	media_drain(&ui)
	active := 0
	for job in media_jobs {if job.worker != nil {active += 1}}
	testing.expect_value(t, active, MEDIA_WORKERS)
	start := time.tick_now()
	for len(media_jobs) > 0 && time.tick_since(start) < 5 * time.Second {
		rl.Wait(50)
		rl.WindowShouldClose()
		media_drain(&ui)
	}
	testing.expect_value(t, len(media_jobs), 0)
	slots := ui.messages[0].attachments[:]
	testing.expect_value(t, len(slots), 5)
	for slot in slots {testing.expect_value(t, slot.state, Att_State.Ready)}
	for i in 0 ..< 3 {
		if text, ok := slots[i].view.(^Txt_View); testing.expect(t, ok) {
			testing.expect_value(t, text.blocks[0].text, fmt.tprintf("File %d", i))
		}
	}
	if image, ok := slots[3].view.(^rl.Texture2D); testing.expect(t, ok) {
		testing.expect_value(t, image.width, i32(72))
	}
	if font, ok := slots[4].view.(^Ttf_View); testing.expect(t, ok) {
		testing.expect_value(t, font.w, i32(640))
	}
	fmt.printf("media workers=%d completed=5 timeline_reloads=0\n", MEDIA_WORKERS)
	media_stop()
	for key, view in txt_views {txt_view_free(view); delete(key)}
	delete(txt_views)
	for key, tex in media_textures {rl.UnloadTexture(tex^); free(tex); delete(key)}
	delete(media_textures)
	for key, view in ttf_views {ttf_view_free(view); delete(key)}
	delete(ttf_views)
	for key in blob_sizes {delete(key)}
	delete(blob_sizes)
	delete(media_jobs); delete(media_inflight)
}

// Run separately so SDL and the global font/layout state have one owner:
// SDL_VIDEODRIVER=dummy tests/odin.sh app -o:speed -- -tests:performance_layout
@(test)
performance_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Benchmark) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1200, 800, "Performance regression")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 131072, {1200, 800})
	defer delete(memory)
	ui := Ui_State {
		row_menu         = -1,
		member_menu      = -1,
		selected_contact = -1,
	}
	g_ui, g_prefs = &ui, &ui.prefs
	ui.prefs.rail_w = RAIL_W_MIN
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	append(&ui.chats, Chat_Row_Ui{group_id = "test", title = "Timeline"})
	ui.unread_mark_id = "message-125"
	ui.blocked["blocked-fixture"] = true
	for i in 0 ..< 1000 {
		append(
			&ui.messages,
			Msg_Ui {
				id = fmt.aprintf("message-%d", i),
				group = strings.clone("test"),
				day = fmt.aprintf("Day %d", i / 125),
				sender = i == 999 ? strings.repeat("Long display name ", 12) : strings.clone("Alice"),
				sender_id = i == 248 || i == 249 ? strings.clone("blocked-fixture") : "",
				origin = {kind = i < 125 ? .Backup : .None},
				thread_of = i == 501 ? strings.clone("message-500") : "",
				body = fmt.aprintf(
					"Message %d. A paragraph with several words to wrap across the conversation pane.",
					i,
				),
			},
		)
	}
	defer {
		for msg in ui.messages {message_free(msg)}
		delete(ui.messages)
		delete(ui.chats)
		delete(ui.accounts)
		delete(ui.blocked); delete(ui.blocked_open); delete(ui.pending)
		thread_clear(&ui); delete(ui.thread_stack)
		jump_clear(&ui); delete(ui.gs_flash_id); delete(ui.gs_flash_group); delete(ui.toast)
		wrap_clear()
		g_ui, g_prefs = nil, nil
	}
	for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 1.0 / 60)}
	data := nendo.scroll(nendo.id("Timeline"))
	testing.expect(t, data.found)
	data.position.y = -(data.content.height - data.viewport.height)
	full, windowed: [7]f64
	full_height: f32
	for pass in 0 ..< 2 {
		for sample in 0 ..< 7 {
			if pass == 0 {for &msg in ui.messages {msg.row_measure = {}}}
			anim_tick(1.0 / 60)
			start := time.tick_now()
			build_layout(&ui, 1.0 / 60)
			ms := time.duration_milliseconds(time.tick_since(start))
			if pass == 0 {full[sample] = ms} else {windowed[sample] = ms}
			testing.expect(t, !layout_overflow)
		}
		if pass == 0 {full_height = nendo.scroll(nendo.id("Timeline")).content.height}
	}
	real := 0
	for _, i in ui.messages {if nendo.element(nendo.id("MsgHead", u32(i))).found {real += 1}}
	testing.expect(
		t,
		real > 0 && real < 100,
		"Only the viewport and overscan should build message bodies",
	)
	testing.expect(t, abs(nendo.scroll(nendo.id("Timeline")).content.height - full_height) < 1)
	testing.expect(t, nendo.element(nendo.id("MsgHead", 999)).found)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 125)).found)
	testing.expect(t, !nendo.element(nendo.id("DayMarker", 125)).found)
	testing.expect(t, !nendo.element(nendo.id("UnreadMarker")).found)
	import_marker := nendo.id("HistoryImportDivider", nendo.id("test:message-125").id)
	testing.expect(t, !nendo.element(import_marker).found)
	slice.sort(full[:]); slice.sort(windowed[:])
	fmt.printf(
		"layout rows=1000 mounted=%d median_ms full=%.3f windowed=%.3f\n",
		real,
		full[3],
		windowed[3],
	)
	commands := build_layout(&ui, 0)
	rl.BeginDrawing()
	draw_frame(commands)
	rl.TakeScreenshot("/tmp/wn-performance-layout.png")
	rl.EndDrawing()
	// Scattered invalidations leave one-entry measured spans on either side of the view.
	data.position.y = -full_height / 2
	for &msg, i in ui.messages {if i % 2 == 1 {msg.row_measure = {}}}
	build_layout(&ui, 0)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 2)).found)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 900)).found)
	testing.expect(t, nendo.element(nendo.id("MsgRow", 3)).found)
	testing.expect(t, nendo.element(nendo.id("MsgRow", 901)).found)
	testing.expect(t, abs(data.content.height - full_height) < 1)
	data.position.y = -max(data.content.height - data.viewport.height, 0)
	build_layout(&ui, 0)
	// A reply can jump to a loaded parent even if neither it nor its markers are mounted.
	reply_jump_hover, reply_jump_group, forced_release = "message-125", "test", true
	handle_reply_jump(&ui)
	forced_release = false
	if !testing.expect_value(t, ui.jump_id, "message-125") {return}
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("MsgHead", 125)).found)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 500)).found)
	ui.reading_pending = {
		message = ui.jump_id,
		offset  = -12,
	}
	for _ in 0 ..< 3 {timeline_scroll_apply(&ui); build_layout(&ui, 0)}
	view := nendo.element(nendo.id("Timeline")).rect
	row := nendo.element(nendo.id("MsgRow", 125))
	testing.expect(t, row.found && abs(row.rect.y - view.y + 12) < 1)
	testing.expect(t, nendo.element(nendo.id("DayMarker", 125)).found)
	testing.expect(t, nendo.element(nendo.id("UnreadMarker")).found)
	testing.expect(t, nendo.element(import_marker).found)
	testing.expect_value(t, ui.jump_id, "")
	// A measured blocked header keeps its height even when the bodies are absent.
	data.position.y = -ui.messages[248].row_top + 30
	build_layout(&ui, 0)
	blocked := nendo.id("BlockedToggle", 248)
	testing.expect(t, nendo.element(blocked).found)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 248)).found)
	blocked_key := message_scope_key("test", ui.messages[248].id)
	ui.blocked_open[blocked_key] = true
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("MsgRow", 248)).found)
	delete_key(&ui.blocked_open, blocked_key)
	build_layout(&ui, 0)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 248)).found)
	thread_push(&ui, "message-500", "test")
	for _ in 0 ..< 3 {build_layout(&ui, 0); timeline_scroll_apply(&ui)}
	build_layout(&ui, 0)
	root := nendo.element(nendo.id("MsgRow", 500))
	testing.expect(t, root.found)
	testing.expect_value(t, ui.messages[500].row_height, root.rect.height)
	testing.expect(t, nendo.element(nendo.id("MsgRow", 501)).found)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 502)).found)
	thread_back(&ui)
	for _ in 0 ..< 3 {build_layout(&ui, 0); timeline_scroll_apply(&ui)}
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("MsgRow", 500)).found)
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 501)).found)
	// A width change must rebuild previously hidden content to measure its wrapping.
	rl.SetWindowSize(900, 800)
	nendo.set_dimensions({900, 800})
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("MsgHead", 999)).found)
	rl.SetWindowSize(1200, 800)
	nendo.set_dimensions({1200, 800})
	for _ in 0 ..< 2 {build_layout(&ui, 0)}
	append(
		&ui.pending,
		Pending_Send{body = "Pending", group_id = "test", account_ref = ui.account_ref},
	)
	ui.scroll_pending = true
	for _ in 0 ..< 3 {build_layout(&ui, 0); timeline_scroll_apply(&ui)}
	build_layout(&ui, 0)
	view = nendo.element(nendo.id("Timeline")).rect
	pending := nendo.element(nendo.id("PendingRow", 0))
	testing.expect(
		t,
		pending.found && abs(view.y + view.height - 8 - pending.rect.y - pending.rect.height) < 1,
	)
	clear(&ui.pending)
	// Scroll to the middle, then grow content above it without moving the reader.
	data.position.y = -full_height / 2
	build_layout(&ui, 0)
	anchor := -1
	for msg, i in ui.messages {
		if msg.row_top + data.position.y >= 0 {anchor = i; break}
	}
	testing.expect(t, anchor > 0)
	testing.expect(t, nendo.element(nendo.id("MsgHead", u32(anchor))).found)
	anchor_y := ui.messages[anchor].row_top + data.position.y
	delete(ui.messages[0].body)
	ui.messages[0].body = strings.clone(
		"A newly decoded attachment.\nLine two.\nLine three.\nLine four.",
	)
	ui.messages[0].row_measure = {}
	build_layout(&ui, 0)
	testing.expect(
		t,
		abs(data.position.y - timeline_draw_offset) > 1,
		"an anchor correction must invalidate the rendered scroll position",
	)
	build_layout(&ui, 0)
	testing.expect(t, abs(data.position.y - timeline_draw_offset) < 1)
	testing.expect(
		t,
		abs(ui.messages[anchor].row_top + data.position.y - anchor_y) < 1,
		"Growing a row above the viewport must preserve the reading position",
	)
	// Holding text at the top must not remount the entire history or resize it.
	data.position.y = 0
	build_layout(&ui, 0)
	height := data.content.height
	first := nendo.element(nendo.id("MsgRow", 0)).rect
	ui.sel_on, ui.sel_block = true, 0
	sel_dragging = true
	for end in ([]int{0, 7, 21}) {
		ui.sel_b = end
		build_layout(&ui, 0)
		testing.expect(
			t,
			!nendo.element(nendo.id("MsgHead", 999)).found,
			"holding text must keep offscreen history virtualized",
		)
		testing.expect(t, abs(data.content.height - height) < 1)
		testing.expect_value(t, nendo.element(nendo.id("MsgRow", 0)).rect, first)
	}
	sel_dragging = false
	sel_clear(&ui)
	// The latest button supersedes an older-history anchor, even mid-page.
	ui.jump_id = strings.clone(ui.messages[0].id)
	ui.timeline_paging = true
	scroll_residual.y = 10
	for _ in 0 ..< 30 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
	button := nendo.element(nendo.id("JumpLatest"))
	testing.expect(t, button.found)
	nendo.set_pointer({button.rect.x + 7, button.rect.y + 7}, .Up)
	forced_release = true
	client: marmot.Client
	handle_chat(&ui, &client)
	forced_release = false
	testing.expect(t, ui.scroll_pending)
	testing.expect_value(t, ui.jump_id, "")
	testing.expect_value(t, scroll_residual, nendo.Vector2{})
	delete(ui.jump_id); ui.jump_id = ""
	// A remote deletion still collapses from its measured height after culling and re-sorting.
	testing.expect(t, !nendo.element(nendo.id("MsgRow", 900)).found)
	before := ui.messages[900].row_height
	ui.messages[900].row_measure = {}
	ui.messages_account = strings.clone(ui.account_ref)
	ui.messages_group = strings.clone(ui.chats[0].group_id)
	records := [?]marmot.Timeline_Message_Record {
		{kind = 9, message_id_hex = "timeline-already-deleted", deleted = true, timeline_at = 1},
		{kind = 9, message_id_hex = "message-900", deleted = true, timeline_at = 2},
	}
	deleted_page := marmot.Timeline_Page {
		messages     = raw_data(records[:]),
		messages_len = len(records),
	}
	timeline_apply(nil, &ui, &deleted_page)
	translation_reflow(&ui, "message-900", "test")
	commands = build_layout(&ui, 0)
	clips: [2]bool
	for command in commands {
		if command.kind != .Scissor_Start {continue}
		for i in 0 ..< len(clips) {clips[i] ||= command.id == nendo.id("MsgRow", u32(i)).id}
	}
	testing.expect_value(t, clips, [2]bool{false, true})
	h := nendo.element(nendo.id("MsgRow", 1)).rect.height
	testing.expect(t, h > TOMBSTONE_H && h <= before)
	for id in ([]string{"timeline-already-deleted", "message-900"}) {
		key, _ := delete_key(&del_seen, [2]string{"test", id})
		delete(key[0]); delete(key[1])
	}
	// A page already in flight must not consume the explicit latest request.
	page: marmot.Timeline_Page
	job := Timeline_Work {
		account = "",
		group   = "test",
		page    = &page,
		paged   = true,
	}
	timeline_job = &job
	timeline_drain(&ui, nil)
	timeline_job, timeline_page = nil, nil // the fixture page is stack-owned
	testing.expect(t, !ui.timeline_paging && ui.scroll_pending)
	delete(ui.messages_account); delete(ui.messages_group)
	messages_collect()
	ui.scroll_pending = false
	// Thread completion wakes a sleeping UI and leaves the event queued.
	rl.WindowShouldClose()
	worker := thread.create(
		proc(_: ^thread.Thread) {time.sleep(20 * time.Millisecond); frame_wake()},
	)
	thread.start(worker)
	start := time.tick_now()
	rl.Wait(1000)
	ms := time.duration_milliseconds(time.tick_since(start))
	thread.join(worker); thread.destroy(worker)
	input: bool
	rl.WindowShouldClose(&input)
	testing.expect(t, input && ms < 500, "Worker completion must interrupt the idle wait")
	fmt.printf("idle worker_wake_ms=%.3f fallback_max_hz=4\n", ms)
	// Unrelated accounts cannot dirty the selected timeline.
	live := Live{}
	append(
		&live.dirty_groups,
		Live_Change{account = strings.clone("other"), group = strings.clone("test")},
	)
	drain_live(&live, &ui, nil)
	delete(live.dirty_groups)
	testing.expect_value(t, ui.selected, 0)
	_ = marmot.Runtime_Event{} // compile the scoped event mirror with this check
}
