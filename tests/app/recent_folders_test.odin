package main

import marmot "../marmot"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"
import "nendo"
import rl "sdlrl"
import sdl "vendor:sdl3"

@(test)
recent_folder_filters :: proc(t: ^testing.T) {
	if !test_isolated("recent_folder_filters") {return}
	context.allocator = runtime.default_context().allocator
	home, err := os.make_directory_temp("", "wn-recent-folders-*", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	previous_config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	os.set_env("XDG_CONFIG_HOME", home)
	defer os.set_env("XDG_CONFIG_HOME", previous_config)
	rl.InitWindow(1280, 800, "Recent folder filters")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1280, 800})
	defer delete(memory)
	ui := Ui_State {
		page        = .Chats,
		selected    = -1,
		row_menu    = -1,
		member_menu = -1,
		prefs       = default_prefs(),
	}
	ui.prefs.reduce_motion, ui.prefs.recent_chats = true, true
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	append(&ui.prefs.folders, "Work", "Empty")
	folder_restore_defaults(&ui)
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "old", title = "Project older", activity_at = 100},
		Chat_Row_Ui{group_id = "other", title = "Outside folder", activity_at = 300},
		Chat_Row_Ui{group_id = "new", title = "Project newer", activity_at = 200},
		Chat_Row_Ui {
			group_id = "archived",
			title = "Project archived",
			activity_at = 400,
			archived = true,
		},
	)
	rules := Folder_Rules {
		match = .All,
	}
	append(&rules.rules, Folder_Rule{kind = .Name_Has, value = "project"})
	ui.prefs.folder_rules["Work"] = rules
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; forced_release = false}
	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		return build_layout(ui, 0)
	}
	click :: proc(t: ^testing.T, ui: ^Ui_State, id: nendo.Id) {
		data := nendo.element(id)
		if !testing.expect(t, data.found) {return}
		b := data.rect
		filters := nendo.element(nendo.id("ChatFilters")).rect
		scroll := nendo.scroll(nendo.id("ChatFilters"))
		if scroll.found {
			if b.x < filters.x {scroll.position.x += filters.x - b.x}
			if b.x + b.width > filters.x + filters.width {
				scroll.position.x -= b.x + b.width - filters.x - filters.width
			}
			frame(ui)
			b = nendo.element(id).rect
		}
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		if !testing.expect(t, nendo.pointer_over(id)) {return}
		forced_release = true
		client: marmot.Client // This local filter action never calls the engine.
		handle_pages(ui, &client)
		forced_release = false
	}
	for _ in 0 ..< 3 {frame(&ui)}
	click(t, &ui, nendo.id("FolderPill", 0))
	commands := frame(&ui)
	testing.expect_value(t, ui.chat_folder, "Work")
	if testing.expect_value(t, len(ui.rail_rows), 2) {
		testing.expect_value(t, ui.rail_rows[0].key, "new")
		testing.expect_value(t, ui.rail_rows[1].key, "old")
	}
	testing.expect(t, !nendo.element(nendo.id("FolderHeader", 0)).found)
	if path := os.get_env("WN_FOLDER_CAPTURE", context.temp_allocator); path != "" {
		rl.BeginDrawing()
		draw_frame(commands)
		rl.TakeScreenshot(strings.clone_to_cstring(path, context.temp_allocator))
		rl.EndDrawing()
	}
	append(&ui.sidebar_filter, "older")
	frame(&ui)
	if testing.expect_value(t, len(ui.rail_rows), 1) {
		testing.expect_value(t, ui.rail_rows[0].key, "old")
	}
	clear(&ui.sidebar_filter)
	click(t, &ui, nendo.id("FolderPill", 1))
	commands = frame(&ui)
	testing.expect_value(t, len(ui.rail_rows), 0)
	found_empty := false
	for command in commands {
		if command.kind != .Text {continue}
		text := command.text.text
		if text == "No chats match this folder." {found_empty = true}
	}
	testing.expect(t, found_empty, "an empty folder does not claim the entire inbox is empty")
	click(t, &ui, nendo.id("ChatListShowAll"))
	frame(&ui)
	testing.expect_value(t, ui.chat_folder, "")
	testing.expect_value(t, len(ui.rail_rows), 3)
	click(t, &ui, nendo.id("FolderPill", 0))
	frame(&ui)
	filters := nendo.scroll(nendo.id("ChatFilters"))
	if testing.expect(t, filters.found) {
		filters.position.x = 0
		frame(&ui)
		row := nendo.element(nendo.id("ChatFilters")).rect
		nendo.set_pointer({row.x + row.width / 2, row.y + row.height / 2}, .Up)
		plain := rl.Vector2{0, -3}
		chat_filter_wheel(&ui, &plain)
		testing.expect_value(t, plain, rl.Vector2{0, -3})
		rl.PushKey(.LEFT_SHIFT, true)
		sideways := rl.Vector2{0, -3}
		chat_filter_wheel(&ui, &sideways)
		rl.PushKey(.LEFT_SHIFT, false)
		testing.expect_value(t, sideways, rl.Vector2{-3, 0})
		nendo.update_scroll(.Off, transmute(nendo.Vector2)sideways, 1.0 / 60)
		frame(&ui)
		testing.expect(t, filters.position.x < 0, "Shift+wheel scrolls the filter row")
	}
	data := nendo.element(nendo.id("ChatViewBtn"))
	b := data.rect
	nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
	forced_release = true
	handle_folder_navigation(&ui)
	forced_release = false
	frame(&ui)
	testing.expect_value(t, ui.chat_folder, "")
	testing.expect(t, !ui.prefs.recent_chats)
	testing.expect(t, nendo.element(nendo.id("FolderPill", 0)).found)
	testing.expect(t, nendo.element(nendo.id("FolderHeader", 0)).found)

	first_filler := len(ui.chats)
	for i in 0 ..< 64 {
		append(
			&ui.chats,
			Chat_Row_Ui{group_id = fmt.aprintf("filler-%d", i), title = "Conversation"},
		)
	}
	rl.SetWindowSize(1280, 420)
	nendo.set_dimensions({1280, 420})
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		search_stop()
		for chat in ui.chats[first_filler:] {delete(chat.group_id)}
		delete(ui.chats)
		delete(ui.sidebar_filter)
		delete(ui.filter_hits)
		text_drag = nil
	}
	client: marmot.Client // Search is queued but workers do not run in this fixture.
	owner := nendo.id("RailContent")
	for query in ([]string{"newer", "no such chat", "conversation"}) {
		if rail := nendo.scroll(owner); rail.found {rail.position.y = 0}
		frame(&ui)
		filter := nendo.element(nendo.id("FilterBox")).rect
		nendo.set_pointer({filter.x + 8, filter.y + 8}, .Down)
		forced_press = true
		handle_chat(&ui, &client)
		forced_press = false
		text_drag = nil
		testing.expect_value(t, ui.focus, Focus.Filter)
		rail := nendo.scroll(owner)
		if !testing.expect(t, rail.found && rail.content.height > rail.viewport.height) {return}
		keep_scroll := query == "conversation"
		offset := (rail.viewport.height - rail.content.height) * (keep_scroll ? 0.5 : 1)
		rail.position.y = offset
		frame(&ui)
		testing.expect(t, !nendo.element(nendo.id("ChatRow", 2)).found)

		for c in query {rl.PushChar(c)}
		handle_chat(&ui, &client)
		testing.expect_value(t, string(ui.sidebar_filter[:]), query)
		nendo.update_scroll(.Off, {}, 1.0 / 60)
		frame(&ui)
		if keep_scroll {
			testing.expect_value(t, nendo.scroll(owner).clip.offset.y, offset)
		} else {
			id := query == "newer" ? nendo.id("ChatRow", 2) : nendo.id("ChatListNoMatch")
			result := nendo.element(id)
			clip := nendo.element(owner).rect
			testing.expect(
				t,
				result.found &&
				result.rect.y >= clip.y &&
				result.rect.y + result.rect.height <= clip.y + clip.height,
				query,
			)
		}

		rl.PushKey(.ESCAPE, true)
		handle_chat(&ui, &client)
		rl.PushKey(.ESCAPE, false)
	}
}

@(test)
inbox_overview_keyboard :: proc(t: ^testing.T) {
	if !test_isolated("inbox_overview_keyboard") {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1280, 700, "Inbox keyboard")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	memory: []u8
	init_layout(&memory, 32768, {1280, 700})
	defer delete(memory)
	ui := Ui_State {
		page        = .Chats,
		selected    = -1,
		row_menu    = -1,
		member_menu = -1,
		account_ref = "offline-fixture",
		prefs       = default_prefs(),
	}
	ui.prefs.reduce_motion, ui.prefs.recent_chats = true, false
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	append(&ui.prefs.folders, "Closed")
	ui.prefs.collapsed_folders["Closed"] = true
	ui.prefs.folder_of["hidden"] = "Closed"
	append(&ui.chats, Chat_Row_Ui{group_id = "hidden", title = "Hidden", activity_at = 100})
	for i in 1 ..= 20 {
		append(
			&ui.chats,
			Chat_Row_Ui {
				group_id = fmt.aprintf("chat-%d", i),
				title = "Conversation",
				activity_at = u64(100 - i),
			},
		)
	}
	ui.chats[20].title = "Only this one"
	edit.init(&ui.ed, context.allocator, context.allocator)
	defer edit.destroy(&ui.ed)
	defer {
		for chat in ui.chats[1:] {delete(chat.group_id)}
		delete(ui.chats); delete(ui.rail_rows); delete(ui.accounts)
		delete(ui.prefs.folders); delete(ui.prefs.collapsed_folders); delete(ui.prefs.folder_of)
		delete(ui.prefs.last_chat); delete(ui.sidebar_filter); delete(ui.compose)
		inbox_cursor_clear(&ui)
	}
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	press :: proc(ui: ^Ui_State, key: rl.KeyboardKey) -> bool {
		rl.PushKey(key, true)
		defer rl.PushKey(key, false)
		return inbox_overview_keys(ui, nil)
	}

	build_layout(&ui, 0)
	testing.expect(t, !press(&ui, .ENTER), "Enter cannot open without a highlight")
	testing.expect(t, press(&ui, .DOWN))
	testing.expect(t, ui.inbox_cursor == "chat-1", "The collapsed folder is skipped")
	testing.expect_value(t, ui.selected, -1)
	ui.focus = .Filter
	testing.expect(t, !press(&ui, .DOWN) && !press(&ui, .ENTER))
	ui.focus, ui.folder_menu_open = .Compose, true
	testing.expect(t, !press(&ui, .DOWN) && !press(&ui, .ENTER))
	ui.folder_menu_open = false
	filter := nendo.element(nendo.id("FilterBox")).rect
	nendo.set_pointer({filter.x + 10, filter.y + filter.height / 2}, .Down)
	rl.PushMouseButton(.LEFT, true)
	rl.PushKey(.DOWN, true)
	client: marmot.Client
	handle_chat(&ui, &client)
	rl.PushKey(.DOWN, false)
	rl.PushMouseButton(.LEFT, false)
	rl.ClearFrameInput()
	nendo.set_pointer({-100, -100}, .Up)
	text_drag, text_drag_box = nil, {}
	testing.expect_value(t, ui.focus, Focus.Filter)
	testing.expect_value(t, ui.inbox_cursor, "chat-1")
	ui.focus = .Compose

	sdl_key :: proc(
		t: ^testing.T,
		kind: sdl.EventType,
		code: sdl.Scancode,
		mods: sdl.Keymod = {},
		repeat := false,
	) {
		ev: sdl.Event
		ev.type, ev.key.scancode, ev.key.mod, ev.key.repeat = kind, code, mods, repeat
		testing.expect(t, sdl.PushEvent(&ev))
	}
	sdl_key(t, .KEY_DOWN, .LSHIFT, sdl.KMOD_LSHIFT)
	sdl_key(t, .KEY_DOWN, .RETURN, sdl.KMOD_LSHIFT)
	sdl_key(t, .KEY_UP, .LSHIFT)
	sdl_key(t, .KEY_UP, .RETURN)
	rl.WindowShouldClose()
	testing.expect(
		t,
		!inbox_overview_keys(&ui, nil),
		"Releasing Shift cannot turn Shift+Enter into Enter",
	)
	rl.ClearFrameInput()
	rl.PushKey(.LEFT_SHIFT, true)
	testing.expect(t, !press(&ui, .DOWN))
	rl.PushKey(.LEFT_SHIFT, false)
	testing.expect_value(t, ui.inbox_cursor, "chat-1")
	ui.mi_open = true
	testing.expect(t, press(&ui, .DOWN))
	testing.expect_value(t, ui.inbox_cursor, "chat-2")
	ui.mi_open = false
	testing.expect(t, press(&ui, .UP))
	testing.expect_value(t, ui.inbox_cursor, "chat-1")

	inbox_cursor_clear(&ui)
	testing.expect(t, press(&ui, .UP), "Up enters at the end of the expanded rows")
	testing.expect_value(t, ui.inbox_cursor, "chat-20")
	testing.expect_value(t, ui.selected, -1)
	commands := build_layout(&ui, 0)
	view := nendo.element(nendo.id("ChatList")).rect
	row := nendo.element(nendo.id("ChatRowSlide", 20))
	testing.expect(
		t,
		row.found &&
		row.rect.y >= view.y &&
		row.rect.y + row.rect.height <= view.y + view.height + 0.01,
	)
	ring := false
	for cmd in commands {
		if cmd.kind == .Border &&
		   cmd.rect == row.rect &&
		   cmd.border.color == ACCENT {ring = true; break}
	}
	testing.expect(t, ring, "The scrolled row displays a keyboard focus ring")

	append(&ui.sidebar_filter, "only this one")
	ui.chats[20], ui.chats[2] = ui.chats[2], ui.chats[20]
	build_layout(&ui, 0)
	sdl_key(t, .KEY_DOWN, .DOWN, repeat = true)
	sdl_key(t, .KEY_DOWN, .RETURN)
	sdl_key(t, .KEY_UP, .RETURN)
	sdl_key(t, .KEY_UP, .DOWN)
	rl.WindowShouldClose()
	if !testing.expect(
		t,
		inbox_overview_keys(&ui, nil) && ui.selected >= 0,
		"Enter wins over a simultaneous repeat",
	) {return}
	rl.ClearFrameInput()
	testing.expect_value(t, ui.chats[ui.selected].group_id, "chat-20")
	testing.expect(t, !press(&ui, .UP), "The overview leaves Up alone in an open chat")

	ui.selected = -1
	build_layout(&ui, 0)
	testing.expect(t, press(&ui, .DOWN))
	clear(&ui.sidebar_filter)
	append(&ui.sidebar_filter, "hidden")
	build_layout(&ui, 0)
	testing.expect(t, !press(&ui, .ENTER), "A filtered-out highlight cannot open a different row")
	testing.expect_value(t, ui.selected, -1)
	testing.expect(t, press(&ui, .DOWN))
	inbox_select_folder(&ui, nil, "Closed")
	build_layout(&ui, 0)
	testing.expect(
		t,
		!press(&ui, .ENTER),
		"An explicit folder change clears the highlight even if the row remains",
	)

	clear(&ui.sidebar_filter)
	inbox_select_folder(&ui, nil, "")
	build_layout(&ui, 0)
	testing.expect(t, press(&ui, .UP))
	build_layout(&ui, 0)
	testing.expect(t, nendo.scroll(nendo.id("ChatList")).clip.offset.y < 0)
	ui.prefs.rail_collapsed = true
	anim_tick(1.0 / 60)
	build_layout(&ui, 0)
	testing.expect(
		t,
		!nendo.element(nendo.id("InboxRows")).found,
		"The collapsed rail unmounts its rows",
	)
	nendo.update_scroll(.Off, {}, 0)
	ui.prefs.rail_collapsed = false
	anim_tick(1.0 / 60)
	build_layout(&ui, 0)
	testing.expect(t, nendo.element(nendo.id("InboxRows")).found)
	testing.expect(
		t,
		!press(&ui, .ENTER),
		"Reopening the rail does not activate its old highlight",
	)

	rl.SetWindowSize(400, 700)
	nendo.set_dimensions({400, 700})
	build_layout(&ui, 0)
	testing.expect(t, press(&ui, .UP))
	build_layout(&ui, 0)
	scroll := nendo.scroll(nendo.id("ChatList"))
	testing.expect(
		t,
		scroll.found && scroll.position.y < 0,
		"The phone inbox scrolls to the highlight",
	)
	nav := nendo.element(nendo.id("Nav", u32(Page.Chats)))
	nendo.set_pointer({nav.rect.x + nav.rect.width / 2, nav.rect.y + nav.rect.height / 2}, .Up)
	if !testing.expect(
		t,
		nav.found && nendo.pointer_over(nendo.id("Nav", u32(Page.Chats))),
	) {return}
	forced_release = true
	handle_pages(&ui, &client)
	forced_release = false
	build_layout(&ui, 0)
	testing.expect_value(t, nendo.scroll(nendo.id("ChatList")).clip.offset.y, 0)
	testing.expect(
		t,
		!press(&ui, .ENTER),
		"Resetting the phone inbox does not activate its old highlight",
	)
	testing.expect_value(t, ui.selected, -1)
}
