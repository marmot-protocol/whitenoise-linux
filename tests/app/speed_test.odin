package main

import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:text/edit"
import "core:thread"
import "core:time"
import "nendo"
import rl "sdlrl"

// SDL_VIDEODRIVER=dummy tests/odin.sh app -- -tests:contacts_layout
@(test)
contacts_layout :: proc(t: ^testing.T) {
	if !test_isolated(.Benchmark) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1200, 800, "Contacts regression")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1200, 800})
	defer delete(memory)
	ui := Ui_State {
		page             = .Contacts,
		selected         = -1,
		row_menu         = -1,
		member_menu      = -1,
		selected_contact = -1,
	}
	ui.prefs.rail_w = RAIL_W_MIN
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Test"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	for i in 0 ..< 1000 {
		append(
			&ui.contacts,
			Contact_Ui {
				id_hex = fmt.aprintf("contact-%d", i),
				name = fmt.aprintf("%c Contact %04d", 'A' + i / 40, i),
			},
		)
	}
	for _ in 0 ..< 5 {build_layout(&ui, 0)}
	testing.expect(t, !nendo.element(nendo.id("GSearchBtn")).found)
	testing.expect(t, !nendo.element(nendo.id("NewChatBtn")).found)
	samples: [31]f64
	for &ms in samples {
		start := time.tick_now()
		build_layout(&ui, 0)
		ms = time.duration_milliseconds(time.tick_since(start))
		free_all(context.temp_allocator)
	}
	slice.sort(samples[:])
	data := nendo.scroll(nendo.id("ContactList"))
	testing.expect(t, data.found)
	full_height := data.content.height
	testing.expect_value(t, full_height, 1000 * f32(50) + 25 * (22 + 6) + 999 * 6)
	for fraction in ([]f32{0, 0.5, 1}) {
		data.position.y = -fraction * (full_height - data.viewport.height)
		commands := build_layout(&ui, 0)
		mounted := 0
		for _, i in ui.contacts {if nendo.element(nendo.id("ContactRow", u32(i))).found {mounted += 1}}
		fmt.printf(
			"contacts=1000 scroll=%.1f mounted=%d median_ms=%.3f p95_ms=%.3f\n",
			fraction,
			mounted,
			samples[15],
			samples[29],
		)
		testing.expect(t, mounted > 0 && mounted < 30)
		testing.expect(
			t,
			abs(nendo.scroll(nendo.id("ContactList")).content.height - full_height) < 1,
		)
		rl.BeginDrawing()
		render_nendo(commands)
		rl.TakeScreenshot(fmt.ctprintf("/tmp/wn-contacts-scroll-%d.png", int(fraction * 2)))
		rl.EndDrawing()
	}
	testing.expect(t, nendo.element(nendo.id("ContactRow", 999)).found)
	clear(&ui.sidebar_filter)
	// The real page handler must focus and edit the displayed search field.
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	client: marmot.Client // this local filtering path never calls Marmot
	box := nendo.element(nendo.id("FilterBox")).rect
	nendo.set_pointer({box.x + 8, box.y + 8}, .Down)
	forced_press = true
	handle_pages(&ui, &client)
	forced_press = false
	text_drag = nil
	nendo.set_pointer({box.x + 8, box.y + 8}, .Up)
	testing.expect_value(t, ui.focus, Focus.Filter)
	for c in "0999" {rl.PushChar(c)}
	handle_pages(&ui, &client)
	testing.expect_value(t, string(ui.sidebar_filter[:]), "0999")
	build_layout(&ui, 0)
	testing.expect(
		t,
		nendo.element(nendo.id("ContactRow", 999)).found,
		"filtering at the bottom must keep the match visible",
	)
	row := nendo.element(nendo.id("ContactRow", 999)).rect
	list := nendo.element(nendo.id("ContactList")).rect
	testing.expect(t, row.y >= list.y && row.y + row.height <= list.y + list.height)
	letter := nendo.element(nendo.id("ContactLetter", 999))
	testing.expect(t, letter.found && letter.rect.y == list.y && row.y == letter.rect.y + 28)
	append(&ui.sidebar_filter, "no match")
	build_layout(&ui, 0)
	for _, i in ui.contacts {testing.expect(t, !nendo.element(nendo.id("ContactRow", u32(i))).found)}
	rl.PushKey(.ESCAPE, true)
	handle_pages(&ui, &client)
	rl.PushKey(.ESCAPE, false)
	testing.expect_value(t, len(ui.sidebar_filter), 0)
	testing.expect_value(t, ui.focus, Focus.Compose)
	for contact in ui.contacts {delete(contact.id_hex); delete(contact.name)}
	delete(ui.contacts); delete(ui.accounts); delete(ui.sidebar_filter)
}

@(test)
chat_refresh_ownership :: proc(t: ^testing.T) {
	// retired_chats is process-global; other tests replace chat rows too.
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	old_retired := retired_chats
	retired_chats = {}
	rows: [dynamic]Chat_Row_Ui
	for i in 0 ..< 1000 {
		fresh := make([dynamic]Chat_Row_Ui)
		append(
			&fresh,
			Chat_Row_Ui{group_id = strings.clone("a"), title = strings.clone("unchanged")},
		)
		append(
			&fresh,
			Chat_Row_Ui{group_id = strings.clone("b"), title = fmt.aprintf("revision %d", i)},
		)
		old := len(rows) > 0 ? raw_data(rows[0].title) : nil
		borrowed := len(rows) > 0 ? rows[1].title : ""
		chats_replace(&rows, fresh)
		if i > 0 {
			testing.expect_value(t, raw_data(rows[0].title), old)
			testing.expect_value(t, borrowed, fmt.tprintf("revision %d", i - 1))
		}
		chats_collect()
	}
	for row in rows {chat_free(row)}
	delete(rows); delete(retired_chats)
	retired_chats = old_retired
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
search_obsolete_filters :: proc(t: ^testing.T) {
	ui := Ui_State {
		account_ref = "account",
		gs_open     = true,
	}
	append(&ui.gs_input, "cafe")
	defer delete(ui.gs_input)
	job := new(Search_Job)
	job.account, job.input = strings.clone("account"), strings.clone("cafe")
	job.revision = search_revision
	defer search_free(job)
	testing.expect(t, search_current(job, &ui))
	ui.account_ref = "other"
	testing.expect(t, !search_current(job, &ui))
	ui.account_ref = "account"
	append(&ui.gs_input, "x")
	testing.expect(t, !search_current(job, &ui))
	resize(&ui.gs_input, 4)
	ui.gs_group = "other-chat"
	testing.expect(t, !search_current(job, &ui))
	ui.gs_group = ""
	ui.gs_sender = "other-sender"
	testing.expect(t, !search_current(job, &ui))
	ui.gs_sender = ""
	ui.gs_attachment = 1
	testing.expect(t, !search_current(job, &ui))
	ui.gs_attachment = 0
	append(&ui.gs_since, "2020-01-01")
	defer delete(ui.gs_since)
	testing.expect(t, !search_current(job, &ui))
	clear(&ui.gs_since)
	ui.gs_error = "invalid sender"
	testing.expect(t, !search_current(job, &ui))
	ui.gs_error = ""
	ui.gs_append = true
	job.append_page = true
	job.cursor_at, job.cursor_id = 123, strings.clone("id-a")
	ui.gs_cursor_at, ui.gs_cursor_id = 123, "id-b"
	testing.expect(t, !search_current(job, &ui))
	ui.gs_cursor_id = "id-a"
	testing.expect(t, search_current(job, &ui))
	job.cursor_group = strings.clone("group-a")
	ui.gs_cursor_group = "group-b"
	testing.expect(t, !search_current(job, &ui))
	ui.gs_cursor_group = "group-a"
	testing.expect(t, search_current(job, &ui))
	ui.gs_open = false
	testing.expect(t, !search_current(job, &ui))
}

@(test)
timeline_scope_changes :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	// Worker results use the process allocator, as in the running app.
	context.allocator = runtime.default_context().allocator
	old := timeline_job
	old_retired := timeline_retired
	timeline_retired = {}
	defer {timeline_job = old; timeline_retired = old_retired}
	job := Timeline_Work {
		account = "account",
		group   = "group",
		search  = "",
	}
	timeline_job = &job
	ui := Ui_State {
		account_ref = "account",
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "group"})
	defer delete(ui.chats)
	testing.expect(t, timeline_scope(&ui, ""))
	testing.expect(t, !timeline_scope(&ui, "new search"))
	ui.account_ref = "other"
	testing.expect(t, !timeline_scope(&ui, ""))
	ui.selected = -1
	testing.expect(t, !timeline_scope(&ui, ""))
	timeline_job = nil
	ui.selected = 0
	ui.account_ref = "account"
	// A failed old scope must not publish its error into the next chat.
	timeline_start(nil, &ui, "")
	thread.join(timeline_job.worker)
	ui.account_ref = "other"
	timeline_drain(&ui, nil)
	testing.expect_value(t, ui.client_status, "")
	testing.expect(t, timeline_job == nil)
	timeline_start(nil, &ui, "")
	thread.join(timeline_job.worker)
	timeline_drain(&ui, nil)
	testing.expect(t, ui.client_status != "")
	testing.expect(t, !ui.timeline_loading)
	delete(ui.client_status)
	delete(ui.timeline_error)
	timeline_stop()
}

@(test)
edit_completion_scope :: proc(t: ^testing.T) {
	old := failed_edits
	failed_edits = {}
	defer {delete(failed_edits); failed_edits = old}
	ui := Ui_State {
		account_ref = "account",
		editing     = strings.clone("message"),
		edit_ticket = 1,
	}
	append(&ui.chats, Chat_Row_Ui{group_id = "group"})
	append(&ui.messages, Msg_Ui{id = "message", kind = KIND_CHAT_MESSAGE, mine = true})
	ui.drafts["account:group"] = "draft"
	defer {delete(ui.chats); delete(ui.messages); delete(ui.compose); delete(ui.drafts)
		delete(ui.client_status)}
	defer clear_edit_target(&ui)
	ed_set(&ui, &ui.compose, "newer typing")
	complete := proc(err: string) -> Op_Done {
		return {
			ticket = 1,
			op = .Edit,
			account = strings.clone("account"),
			group = strings.clone("group"),
			target = strings.clone("message"),
			content = strings.clone("submitted"),
			err = strings.clone(err),
		}
	}
	edit_complete(&ui, complete(""))
	testing.expect_value(t, ui.edit_ticket, 0)
	testing.expect_value(t, string(ui.compose[:]), "newer typing")
	testing.expect_value(t, ui.editing, "message")
	ui.account_ref = "other"
	too_large := complete("too large")
	too_large.status = .EVENT_TOO_LARGE
	edit_complete(&ui, too_large)
	testing.expect_value(t, ui.client_status, "Couldn't save the edit. Shorten it and try again.")
	delete(ui.client_status)
	ui.client_status = ""
	edit_complete(&ui, complete("offline"))
	edit_restore(&ui)
	testing.expect_value(t, string(ui.compose[:]), "newer typing")
	ui.account_ref = "account"
	ui.messages[0].kind = KIND_AGENT_ITEM
	edit_restore(&ui)
	testing.expect_value(t, string(ui.compose[:]), "newer typing")
	ui.messages[0].kind = KIND_CHAT_MESSAGE
	ui.chats[0].reinitialized = true
	edit_restore(&ui)
	testing.expect_value(t, string(ui.compose[:]), "newer typing")
	ui.chats[0].reinitialized = false
	edit_restore(&ui)
	testing.expect_value(t, string(ui.compose[:]), "submitted")
	testing.expect_value(t, ui.editing, "message")
	edit_complete(&ui, complete(""))
	testing.expect_value(t, len(failed_edits), 0)
	testing.expect_value(t, ui.editing, "")
	testing.expect_value(t, string(ui.compose[:]), "draft")
}

// SDL and nendo globals need a dedicated run, as with performance_layout.
@(test)
performance_sidebar :: proc(t: ^testing.T) {
	if !test_isolated(.Benchmark) {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1200, 800, "Sidebar regression")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1200, 800})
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
	for i in 0 ..< 100 {
		append(
			&ui.messages,
			Msg_Ui {
				id = fmt.aprintf("message-%d", i),
				sender = strings.clone("Alice"),
				body = fmt.aprintf(
					"Message %d. A paragraph with several words to wrap across the conversation pane.",
					i,
				),
			},
		)
	}
	for i in 0 ..< 1000 {
		append(
			&ui.chats,
			Chat_Row_Ui {
				group_id = fmt.aprintf("chat-%d", i),
				title = fmt.aprintf("Conversation %d", i),
				preview = "A short preview with several words.",
			},
		)
	}
	for _ in 0 ..< 5 {
		anim_tick(1.0 / 60)
		nendo.update_scroll(.Off, {}, 1.0 / 60)
		build_layout(&ui, 1.0 / 60)
	}
	data := nendo.scroll(nendo.id("ChatList"))
	testing.expect(t, data.found)
	testing.expect(t, nendo.scroll(nendo.id("Timeline")).found)
	testing.expect_value(t, len(ui.rail_rows), 1000)
	samples: [31]f64
	for &ms in samples {
		anim_tick(1.0 / 60)
		nendo.update_scroll(.Off, {}, 1.0 / 60)
		start := time.tick_now()
		build_layout(&ui, 1.0 / 60)
		ms = time.duration_milliseconds(time.tick_since(start))
		free_all(context.temp_allocator)
	}
	slice.sort(samples[:])
	fmt.printf("sidebar chats=1000 median_ms=%.3f p95_ms=%.3f\n", samples[15], samples[29])
	for fraction in ([]f32{0, 0.5, 1}) {
		data = nendo.scroll(nendo.id("ChatList"))
		data.position.y = -fraction * (data.content.height - data.viewport.height)
		nendo.update_scroll(.Off, {}, 0)
		build_layout(&ui, 0)
		mounted := 0
		for _, i in ui.chats {if nendo.element(nendo.id("ChatRow", u32(i))).found {mounted += 1}}
		testing.expect(t, mounted > 0 && mounted < 30)
	}
	testing.expect(t, nendo.element(nendo.id("ChatRow", 999)).found)

	append(&ui.prefs.folders, "Work", "Closed", "Empty")
	for i in 0 ..< 500 {
		ui.prefs.folder_of[ui.chats[i].group_id] = "Work"
	}
	ui.prefs.folder_of[ui.chats[500].group_id] = "Closed"
	ui.prefs.collapsed_folders["Closed"] = true
	ui.prefs.reduce_motion = true
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		delete(ui.prefs.folders)
		delete(ui.prefs.folder_of)
		delete(ui.prefs.collapsed_folders)
		delete(ui.prefs.last_chat)
	}
	for height in ([2]i32{800, 420}) {
		rl.SetWindowSize(1200, height)
		nendo.set_dimensions({1200, f32(height)})
		build_layout(&ui, 0)
		nendo.update_scroll(.Off, {}, 0)
		owner := nendo.id(height == 800 ? "ChatList" : "RailContent")
		data = nendo.scroll(owner)
		if !testing.expect(t, data.found) {return}
		data.position.y = 0
		build_layout(&ui, 0)
		first, last := nendo.id("ChatRow", 0), nendo.id("ChatRow", 999)
		testing.expect(t, nendo.element(first).found && !nendo.element(last).found)
		testing.expect_value(t, len(ui.rail_rows), 999)
		rows := nendo.element(nendo.id("InboxRows"))
		testing.expect_value(t, rows.rect.height, 3 * f32(34) + 999 * chat_row_height() + 1001 * 2)

		// Cycling backwards from the first conversation wraps to an unmounted row.
		inbox_cycle(&ui, nil, -1)
		testing.expect_value(t, ui.selected, 999)
		commands := build_layout(&ui, 0)
		view := nendo.element(owner).rect
		row := nendo.element(last)
		testing.expect(
			t,
			row.found &&
			row.rect.y >= view.y &&
			row.rect.y + row.rect.height <= view.y + view.height + 0.01,
		)
		mounted := 0
		for _, i in ui.chats {
			if nendo.element(nendo.id("ChatRow", u32(i))).found {mounted += 1}
		}
		testing.expect(t, mounted > 0 && mounted < 30)
		if height == 420 {
			rl.BeginDrawing()
			draw_frame(commands)
			rl.TakeScreenshot("/tmp/wn-sidebar-regression.png")
			rl.EndDrawing()
		}

		inbox_cycle(&ui, nil, 1)
		testing.expect_value(t, ui.selected, 0)
		build_layout(&ui, 0)
		row = nendo.element(first)
		testing.expect(
			t,
			row.found &&
			row.rect.y >= view.y &&
			row.rect.y + row.rect.height <= view.y + view.height + 0.01,
		)
		if height == 800 {
			data = nendo.scroll(owner)
			data.position.y = -(36 + 500 * (chat_row_height() + 2))
			build_layout(&ui, 0)
			closed := nendo.element(nendo.id("FolderHeader", 1))
			unfiled := nendo.element(nendo.id("FolderHeader", 3))
			testing.expect(t, closed.found && closed.rect.y == view.y)
			testing.expect(t, unfiled.found && unfiled.rect.y == closed.rect.y + 36)
			testing.expect(t, !nendo.element(nendo.id("ChatRow", 500)).found)
		}
	}

	// Two one-chat folders fit on screen; the second moves when the first closes.
	rl.SetWindowSize(1200, 800)
	all_chats := ui.chats
	ui.chats = {}
	append(&ui.chats, all_chats[0], all_chats[500])
	ui.prefs.collapsed_folders["Closed"] = false
	ui.prefs.motion_override, ui.prefs.reduce_motion = true, false
	step := TRANSITION_DUR / 2000
	for _ in 0 ..< 2 {
		nendo.set_dimensions({1200, 800})
		build_layout(&ui, step)
	}
	header_id, row_id := nendo.id("FolderHeader", 1), nendo.id("ChatRow", 1)
	header, row := nendo.element(header_id), nendo.element(row_id)
	testing.expect(t, header.found && row.found)
	ui.prefs.collapsed_folders["Work"] = true
	for _ in 0 ..< 2 {build_layout(&ui, step)}
	moved := nendo.element(header_id).rect.y
	settled := header.rect.y - chat_row_height() - 2
	testing.expect(t, settled < moved && moved < header.rect.y, "the second header must glide")
	testing.expect_value(t, nendo.element(row_id).rect.y - moved, row.rect.y - header.rect.y)
	build_layout(&ui, step)
	testing.expect_value(t, nendo.element(header_id).rect.y, settled)

	delete(ui.chats)
	ui.chats = all_chats
	ui.page = .Archived
	ui.archived = ui.chats
	for width in ([2]i32{1200, 400}) {
		rl.SetWindowSize(width, 800)
		for _ in 0 ..< 3 {
			nendo.set_dimensions({f32(width), 800})
			nendo.update_scroll(.Off, {}, 0)
			build_layout(&ui, 0)
		}
		archive_id := nendo.id(width == 1200 ? "ArchivedList" : "ArchivedPage")
		for fraction in ([]f32{0, 0.5, 1}) {
			archive := nendo.scroll(archive_id)
			if !testing.expect(t, archive.found) {return}
			travel := archive.content.height - archive.viewport.height
			if !testing.expect(t, travel > 0) {return}
			archive.position.y = -fraction * travel
			nendo.update_scroll(.Off, {}, 0)
			build_layout(&ui, 0)
			mounted := 0
			for chat in ui.archived {
				key := nendo.id(chat.group_id).id
				row := nendo.element(nendo.id("ArchivedRow", key))
				if !row.found {continue}
				mounted += 1
				testing.expect(t, nendo.element(nendo.id("ChatUnarch", key)).found)
			}
			testing.expect(t, mounted > 0 && mounted < 30)
		}
		viewport := nendo.element(archive_id).rect
		last := nendo.element(nendo.id("ArchivedRow", nendo.id(ui.archived[999].group_id).id))
		testing.expect(t, last.found && last.rect.y >= viewport.y)
		testing.expectf(
			t,
			last.rect.y + last.rect.height <= viewport.y + viewport.height + 0.01,
			"Archive width %d: last row %v must fit in %v",
			width,
			last.rect,
			viewport,
		)
	}

	// Restoring the only chat in one folder moves the next section as a unit.
	ui.archived = make([dynamic]Chat_Row_Ui, 0, 2)
	defer delete(ui.archived)
	append(&ui.archived, ui.chats[0], ui.chats[500])
	rl.SetWindowSize(1200, 800)
	for _ in 0 ..< 2 {
		nendo.set_dimensions({1200, 800})
		build_layout(&ui, step)
	}
	first_header := nendo.element(nendo.id("ArchiveFolder", 0))
	header_id = nendo.id("ArchiveFolder", 1)
	row_id = nendo.id("ArchivedRow", nendo.id(ui.chats[500].group_id).id)
	header, row = nendo.element(header_id), nendo.element(row_id)
	testing.expect(t, first_header.found && header.found && row.found)
	ordered_remove(&ui.archived, 0)
	for _ in 0 ..< 2 {build_layout(&ui, step)}
	moved = nendo.element(header_id).rect.y
	testing.expectf(
		t,
		first_header.rect.y < moved && moved < header.rect.y,
		"Folder should move from %v toward %v, but is at %v",
		header.rect.y,
		first_header.rect.y,
		moved,
	)
	testing.expect_value(t, nendo.element(row_id).rect.y - moved, row.rect.y - header.rect.y)
	build_layout(&ui, step)
	testing.expect_value(t, nendo.element(header_id).rect.y, first_header.rect.y)

	for msg in ui.messages {message_free(msg)}
	delete(ui.messages)
	wrap_clear()
	for row in ui.chats {delete(row.group_id); delete(row.title)}
	delete(ui.chats); delete(ui.accounts); delete(ui.rail_rows)
	g_ui, g_prefs = nil, nil
}
