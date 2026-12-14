package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:text/edit"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// SDL and nendo are process-global; run this test alone with ODIN_TEST_NAMES.
@(test)
mobile_chat_layout_boundaries :: proc(t: ^testing.T) {
	if !test_isolated("mobile_chat_layout_boundaries") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(360, 640, "Mobile conversation layouts")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	memory: []u8
	init_layout(&memory, 32768, {360, 640})
	defer delete(memory)
	ui := Ui_State {
		page             = .Chats,
		selected         = 0,
		selected_contact = -1,
		row_menu         = -1,
		member_menu      = -1,
		member_nick      = -1,
		prefs            = default_prefs(),
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	ui.prefs.reduce_motion = true
	ed_set(&ui, &ui.compose, "A draft")
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Mobile"})
	append(
		&ui.chats,
		Chat_Row_Ui {
			group_id = "mobile-chat",
			title = strings.repeat("LongConversationTitle", 8, context.temp_allocator),
		},
	)
	append(
		&ui.messages,
		Msg_Ui {
			id = "mobile-message",
			sender = "Someone with a very long display name",
			body = "A message with touch-accessible actions.",
		},
	)
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	defer {
		delete(ui.accounts)
		delete(ui.chats)
		delete(ui.messages)
		delete(ui.compose)
		delete(ui.mention_cands)
		delete(ui.poll_question)
		for input in ui.poll_inputs {delete(input)}
		delete(ui.poll_inputs)
	}
	inside :: proc(inner, outer: nendo.Rect) -> bool {
		return(
			inner.x >= outer.x - 0.1 &&
			inner.y >= outer.y - 0.1 &&
			inner.x + inner.width <= outer.x + outer.width + 0.1 &&
			inner.y + inner.height <= outer.y + outer.height + 0.1 \
		)
	}
	for size in ([][2]i32{{320, 568}, {360, 640}, {390, 740}, {430, 860}, {360, 332}, {493, 260}}) {
		rl.SetWindowSize(size[0], size[1])
		UI_ZOOM = 1
		refresh_ui_scale()
		width, height := f32(size[0]), f32(size[1])
		nendo.set_dimensions({width, height})
		for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
		pane := nendo.element(nendo.id("ChatPane")).rect
		for id in ([]string{"ChatHeader", "Composer", "ComposeBox", "SendBtn"}) {
			data := nendo.element(nendo.id(id))
			testing.expect(t, data.found && inside(data.rect, pane), id)
		}
		send := nendo.element(nendo.id("SendBtn")).rect
		testing.expect(
			t,
			send.width >= 44 && send.height >= 44,
			"send stays touch-sized and pinned",
		)
		// One header row: back, title, search and the overflow menu.
		header := nendo.element(nendo.id("ChatHeader")).rect
		for id in ([]string{"ChatBack", "SearchBtn", "ChatHeadMore"}) {
			data := nendo.element(nendo.id(id))
			box := data.rect
			testing.expect(
				t,
				data.found && box.width >= 44 && box.height >= 44 && inside(box, header),
				id,
			)
		}
		testing.expect(t, header.height <= 60, "phone header stays one row")

		poll_reset(&ui)
		if height >= 568 {
			for _ in 0 ..< 2 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
			fields := nendo.element(nendo.id("PollFields")).rect
			duration := nendo.element(nendo.id("PollDurationRow"))
			testing.expectf(
				t,
				duration.found && inside(duration.rect, fields),
				"duration controls %v must fit in %v at %dx%d",
				duration.rect,
				fields,
				size[0],
				size[1],
			)
		}
		for len(ui.poll_inputs) < POLL_OPTS_CAP {append(&ui.poll_inputs, [dynamic]u8{})}
		for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
		composer := nendo.element(nendo.id("ComposeBox")).rect
		pane = nendo.element(nendo.id("ChatPane")).rect
		testing.expect(t, inside(composer, pane), "poll composer stays inside the chat")
		fields := nendo.element(nendo.id("PollFields"))
		testing.expect(
			t,
			fields.found && inside(fields.rect, composer),
			"options are in the composer",
		)
		for id in ([]string{"ComposeClip", "PollCancel", "SendBtn"}) {
			control := nendo.element(nendo.id(id))
			testing.expect(t, control.found && inside(control.rect, composer), id)
			testing.expect(t, control.rect.y + control.rect.height <= fields.rect.y, id)
		}
		if height < 400 {
			scroll := nendo.scroll(nendo.id("PollFields"))
			testing.expect(
				t,
				scroll.found && scroll.content.height > scroll.viewport.height,
				"the poll options scroll without taking Send offscreen",
			)
		}
		poll_close(&ui)

		for _ in 0 ..< 3 {
			nendo.begin()
			gsearch_modal(&ui)
			nendo.end(0)
		}
		search := nendo.element(nendo.id("GsModal")).rect
		testing.expect(
			t,
			inside(search, {0, 0, width, height}),
			"global search remains within the viewport",
		)
		sender := nendo.element(nendo.id("GsSenderInput")).rect
		known := nendo.element(nendo.id("GsKnownSenderBox")).rect
		testing.expect(
			t,
			known.y >= sender.y + sender.height - 0.1,
			"known-sender action moves below the text field on phones",
		)
		ui.focus = .Compose
	}

	rl.SetWindowSize(1024, 700)
	for zoom in ([]int{50, 100, 150, 175, 200}) {
		ui.prefs.zoom_pct = zoom
		apply_zoom(&ui)
		refresh_ui_scale()
		viewport := nendo.Rect{0, 0, 1024 / UI_ZOOM, 700 / UI_ZOOM}
		nendo.set_dimensions({viewport.width, viewport.height})
		for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
		timeline := nendo.element(nendo.id("Timeline")).rect
		message := nendo.element(nendo.id("MsgRow", 0))
		send := nendo.element(nendo.id("SendBtn"))
		testing.expectf(
			t,
			message.found && message.rect.height > 0 && inside(message.rect, timeline),
			"at %d%% zoom, message %v must fit in the timeline %v",
			zoom,
			message.rect,
			timeline,
		)
		testing.expect(t, send.found && inside(send.rect, viewport))
		testing.expect(t, timeline.y + timeline.height <= send.rect.y)
	}
	ui.compose_more = true
	for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
	draft := nendo.element(nendo.id("ComposeClip")).rect
	tools := nendo.element(nendo.id("ComposeTools")).rect
	testing.expect(
		t,
		draft.height > 0 && inside(draft, tools),
		"short draft fits beside the tools",
	)
	testing.expect(
		t,
		nendo.element(nendo.id("ComposeTimestampBtn")).found,
		"More tools keeps the unpinned shortcut",
	)
	ui.compose_more = false
	ui.prefs.zoom_pct = 100
	UI_ZOOM = 1
	refresh_ui_scale()

	// The overflow menu opens on a tap, stays on screen, and closes on a
	// tap elsewhere.
	rl.SetWindowSize(360, 640)
	nendo.set_dimensions({360, 640})
	for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
	forced_release = true
	defer forced_release = false
	client: marmot.Client
	more := nendo.element(nendo.id("ChatHeadMore")).rect
	nendo.set_pointer({more.x + 2, more.y + 2}, .Up)
	handle_chat(&ui, &client)
	testing.expect(t, ui.chat_head_menu, "overflow tap opens the menu")
	for _ in 0 ..< 3 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
	menu := nendo.element(nendo.id("ChatHeadMenu"))
	testing.expect(t, menu.found && inside(menu.rect, {0, 0, 360, 640}), "menu on screen")
	for id in ([]string{"FilesBtn", "BellBtn", "MembersBtn"}) {
		testing.expect(t, nendo.element(nendo.id(id)).found, id)
	}
	nendo.set_pointer({20, 600}, .Up)
	handle_chat(&ui, &client)
	testing.expect(t, !ui.chat_head_menu, "a tap elsewhere closes the menu")

	forced_release = false
	press_at :: proc(ui: ^Ui_State, point: nendo.Vector2) {
		nendo.set_pointer(point, .Down)
		forced_press = true
		build_layout(ui, 0)
		forced_press = false
	}
	for text in ([]string{"", "Short draft", "Two\nlines"}) {
		ed_set(&ui, &ui.compose, text)
		for _ in 0 ..< 3 {build_layout(&ui, 0)}
		testing.expect(t, !nendo.element(nendo.id("ComposeJumps")).found, text)
	}
	draft_text := strings.repeat("Line of draft text 🔥\nabcd\n", 15, context.temp_allocator)
	ed_set(&ui, &ui.compose, draft_text)
	ed_begin(&ui, &ui.compose)
	middle := 7 * len("Line of draft text 🔥\nabcd\n")
	selection := [2]int{middle, middle + 8}
	ui.ed.selection = selection
	ed_end(&ui, &ui.compose)
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	view := nendo.scroll(nendo.id("ComposeClip"))
	testing.expect(t, view.content.height > view.viewport.height)
	tap_jump :: proc(ui: ^Ui_State, client: ^marmot.Client, rect: nendo.Rect) {
		x, y := rect.x + rect.width / 2, rect.y + rect.height / 2
		rl.InjectFinger(.Down, x, y)
		_ = rl.WindowShouldClose()
		nendo.set_pointer(transmute(nendo.Vector2)rl.GetMousePosition(), .Down)
		build_layout(ui, 0)
		rl.InjectFinger(.Up, x, y)
		_ = rl.WindowShouldClose()
		nendo.set_pointer(transmute(nendo.Vector2)rl.GetMousePosition(), .Up)
		handle_chat(ui, client)
		rl.ClearFrameInput()
		rl.UseMouse()
	}
	for id, i in ([2]string{"ComposeStart", "ComposeEnd"}) {
		button := nendo.element(nendo.id(id))
		tools := nendo.element(nendo.id("ComposeTools")).rect
		if !testing.expect(t, button.found && inside(button.rect, tools), id) {return}
		testing.expect(t, button.rect.width >= 44 && button.rect.height >= 44, id)
		tap_jump(&ui, &client, button.rect)
		testing.expect_value(t, ui.focus, Focus.Compose)
		testing.expect_value(t, string(ui.compose[:]), draft_text)
		testing.expect_value(t, ui.ed.selection, selection)
		build_layout(&ui, 0)
		line := i == 0 ? 0 : len(compose_lines(draft_text)) - 1
		clip := nendo.element(nendo.id("ComposeClip")).rect
		row := nendo.element(nendo.id("ComposeLine", u32(line))).rect
		testing.expect(t, inside(row, clip), "the requested draft edge is visible after the jump")
	}
	rl.PushKey(.LEFT_CONTROL, true)
	for key, i in ([2]rl.KeyboardKey{.HOME, .END}) {
		edge := i == 0 ? 0 : len(draft_text)
		line := i == 0 ? 0 : len(compose_lines(draft_text)) - 1
		clip := nendo.element(nendo.id("ComposeClip")).rect
		row_id := nendo.id("ComposeLine", u32(line))
		for attempt in 0 ..< 2 {
			if attempt == 1 {
				opposite := nendo.id(i == 0 ? "ComposeEnd" : "ComposeStart")
				tap_jump(&ui, &client, nendo.element(opposite).rect)
				build_layout(&ui, 0)
				testing.expect_value(t, ui.ed.selection, [2]int{edge, edge})
				testing.expect(
					t,
					!inside(nendo.element(row_id).rect, clip),
					"the tap scrolls away from the caret",
				)
			}
			rl.PushKey(key, true)
			handle_chat(&ui, &client)
			rl.PushKey(key, false)
			testing.expect_value(t, ui.ed.selection, [2]int{edge, edge})
			for _ in 0 ..< 2 {build_layout(&ui, 0)}
			testing.expect(
				t,
				inside(nendo.element(row_id).rect, clip),
				"the keyboard jump reveals the caret",
			)
		}
	}
	rl.PushKey(.LEFT_CONTROL, false)

	dictation: Helper_Ipc
	ui.stt.file = &dictation
	build_layout(&ui, 0)
	testing.expect(
		t,
		!nendo.element(nendo.id("ComposeJumps")).found,
		"dictation owns the composer",
	)
	ui.stt.file = nil

	UI_ZOOM = 2
	refresh_ui_scale()
	rl.SetWindowSize(360, 360)
	nendo.set_dimensions({180, 180})
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	compact_tools := nendo.element(nendo.id("ComposeTools")).rect
	for id in ([3]string{"ComposeStart", "ComposeEnd", "SendBtn"}) {
		button := nendo.element(nendo.id(id))
		testing.expect(
			t,
			button.found &&
			inside(button.rect, compact_tools) &&
			inside(button.rect, {0, 0, 180, 180}),
			id,
		)
		testing.expect(t, button.rect.width * UI_ZOOM >= 44, "touch target at 200% zoom")
	}
	UI_ZOOM = 1
	refresh_ui_scale()
	rl.SetWindowSize(360, 640)
	nendo.set_dimensions({360, 640})

	npub := hex_npub("66675158e6338fe89fda418e42a0bf2a7a2b132504dd347f015a18971b644430")
	defer delete(npub)
	line := fmt.tprintf("Hi @%s", npub)
	old_body_fs := BODY_FS
	BODY_FS = 22
	lines := strings.repeat(fmt.tprintf("%s\n", line), 6, context.temp_allocator)
	ed_set(&ui, &ui.compose, fmt.tprintf("%s%s", lines, line))
	for _ in 0 ..< 3 {build_layout(&ui, 0)}
	view = nendo.scroll(nendo.id("ComposeClip"))
	testing.expect(
		t,
		view.content.height > view.viewport.height &&
		nendo.element(nendo.id("ComposeJumps")).found,
		"tall mention rows overflow",
	)
	BODY_FS = old_body_fs

	config := ui.prefs.composer
	ui.prefs.composer = composer_config(&ui.prefs)^
	ui.prefs.composer.layout = .Expanded
	ui.prefs.composer.slots[.Voice] = .Right
	ui.prefs.composer.slots[.Timestamp] = .Menu
	ed_set(&ui, &ui.compose, "")
	build_layout(&ui, 0)
	mic := nendo.element(nendo.id("MicBtn"))
	if !testing.expect(t, mic.found) {return}
	point := nendo.Vector2{mic.rect.x + mic.rect.width - 1, mic.rect.y + mic.rect.height / 2}
	press_at(&ui, point)
	if !testing.expect(t, nendo.pointer_over(nendo.id("MicBtn"))) {return}
	rl.PushChar('x')
	handle_chat(&ui, &client)
	build_layout(&ui, 0)
	nendo.set_pointer(point, .Up)
	if !testing.expect(t, nendo.pointer_over(nendo.id("SendBtn"))) {return}
	forced_release = true
	handle_chat(&ui, &client)
	forced_release = false
	testing.expect(
		t,
		len(ui.pending) == 0 && string(ui.compose[:]) == "x",
		"releasing a microphone press over Send keeps the draft",
	)

	press_at(&ui, point)
	nendo.set_pointer(point, .Up)
	forced_release = true
	handle_chat(&ui, &client)
	forced_release = false
	if testing.expect_value(t, len(ui.pending), 1) {
		testing.expect_value(t, ui.pending[0].body, "x")
	}
	testing.expect_value(t, string(ui.compose[:]), "")
	for &pending in ui.pending {free_pending(&pending)}
	delete(ui.pending)
	ui.pending = nil

	ui.prefs.composer.slots[.GM] = .Left
	ui.prefs.composer.slots[.Timestamp] = .Left
	build_layout(&ui, 0)
	gm := nendo.element(nendo.id("GmBtn"))
	if !testing.expect(t, gm.found) {return}
	point = {gm.rect.x + gm.rect.width / 2, gm.rect.y + gm.rect.height / 2}
	press_at(&ui, point)
	rl.PushChar('x')
	handle_chat(&ui, &client)
	build_layout(&ui, 0)
	nendo.set_pointer(point, .Up)
	if !testing.expect(t, nendo.pointer_over(nendo.id("ComposeTimestampBtn"))) {return}
	forced_release = true
	handle_chat(&ui, &client)
	forced_release = false
	testing.expect(
		t,
		!ui.timestamp.open && string(ui.compose[:]) == "x",
		"a shifted shortcut cannot take another button's click",
	)
	ui.prefs.composer = config

	ed_set(&ui, &ui.compose, "/poll?")
	rl.PushKey(.BACKSPACE, true)
	handle_chat(&ui, &client)
	rl.PushKey(.BACKSPACE, false)
	testing.expect(
		t,
		!ui.poll_open && string(ui.compose[:]) == "/poll",
		"deleting text does not run a command",
	)

	ed_set(&ui, &ui.compose, "/pol")
	rl.PushChar('l')
	handle_chat(&ui, &client)
	testing.expect(
		t,
		ui.poll_open && len(ui.compose) == 0,
		"typing the last letter opens the poll",
	)
	ed_set(&ui, &ui.poll_question, "Where should we meet?")
	ui.search_open = true
	ui.focus = .Search
	build_layout(&ui, 0)
	testing.expect(t, !nendo.element(nendo.id("PollFields")).found, "search hides the poll form")
	phone_back_action(&ui)
	build_layout(&ui, 0)
	testing.expect(
		t,
		nendo.element(nendo.id("PollFields")).found &&
		string(ui.poll_question[:]) == "Where should we meet?",
		"Back from search resumes the poll draft",
	)

	rl.SetWindowSize(360, 300)
	nendo.set_dimensions({360, 300})
	ui.poll_ticket = 1
	phone_back_action(&ui)
	build_layout(&ui, 0)
	testing.expect(
		t,
		nendo.element(nendo.id("PollBusy")).found && ui.poll_ticket == 1,
		"Back keeps an in-flight publish visible",
	)
	settings := nendo.element(nendo.id("Nav", u32(Page.Settings)))
	testing.expect(t, settings.found && inside(settings.rect, {0, 0, 360, 300}))
	nendo.set_pointer(
		{settings.rect.x + settings.rect.width / 2, settings.rect.y + settings.rect.height / 2},
		.Up,
	)
	forced_release = true
	handle_pages(&ui, &client)
	forced_release = false
	testing.expect(
		t,
		ui.page == .Settings && ui.poll_ticket == 1,
		"switch pages without stopping the publish",
	)
	ui.page = .Chats
	ui.poll_ticket = 0
	phone_back_action(&ui)
	testing.expect(t, !ui.poll_open, "Back closes a poll that is not sending")
	rl.SetWindowSize(360, 640)
	nendo.set_dimensions({360, 640})

	job := Timeline_Work {
		account = "offline-fixture",
		group   = "mobile-chat",
	}
	previous_job := timeline_job
	timeline_job = &job
	defer {
		thread_clear(&ui)
		timeline_job = previous_job
		delete(job.thread_request.parent)
		delete(ui.thread_stack)
		delete(ui.toast)
	}
	thread_push(&ui, "mobile-message", "mobile-chat")
	ed_set(&ui, &ui.compose, "/pol")
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("ThreadPlacementBusy")).found)
	testing.expect(t, nendo.element(nendo.id("ComposeClip")).found)
	testing.expect(t, !nendo.element(nendo.id("SendBtn")).found)
	rl.PushChar('l')
	handle_chat(&ui, &client)
	testing.expect(t, !ui.poll_open && string(ui.compose[:]) == "/poll")

	job.thread_result = {job.thread_request.revision, .Ready}
	timeline_drain(&ui, &client)
	perform_composer_action(&ui, .Poll)
	ed_set(&ui, &ui.poll_question, "Where should we meet?")
	append(&ui.poll_inputs[0], "Here")
	append(&ui.poll_inputs[1], "There")
	build_layout(&ui, 0)
	send := nendo.element(nendo.id("SendBtn"))
	if !testing.expect(t, send.found) {return}
	point = {send.rect.x + send.rect.width / 2, send.rect.y + send.rect.height / 2}
	press_at(&ui, point)
	// A stale click can land after the native result changes, before redraw.
	job.thread_result = {job.thread_request.revision, .Unavailable}
	timeline_drain(&ui, &client)
	forced_release = true
	nendo.set_pointer(point, .Up)
	testing.expect(t, handle_poll(&ui, &client))
	forced_release = false
	testing.expect(t, ui.poll_open && ui.poll_ticket == 0)
	testing.expect_value(t, string(ui.poll_question[:]), "Where should we meet?")
	testing.expect_value(t, string(ui.poll_inputs[0][:]), "Here")
	testing.expect_value(t, string(ui.poll_inputs[1][:]), "There")
}
