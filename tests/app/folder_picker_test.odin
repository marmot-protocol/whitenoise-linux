package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"

import "nendo"
import rl "sdlrl"

// SDL and nendo own process globals, so the canonical suite runs this alone.
@(test)
folder_picker_dispatch :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Folder picker")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	locale := g_prefs != nil ? g_prefs.locale : "en"
	set_locale("en")
	defer set_locale(locale)
	previous := nendo.current_context()
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer {nendo.set_context(previous); delete(memory)}
	ui := Ui_State {
		page          = .Chats,
		selected      = 0,
		row_menu      = -1,
		member_menu   = -1,
		audit_scanned = true,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	ui.account_ref = "offline-fixture"
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	append(&ui.chats, Chat_Row_Ui{group_id = "offline-chat", title = "Example chat"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; forced_release = false; text_field_live = false}

	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		return build_layout(ui, 0)
	}
	click :: proc(t: ^testing.T, id: nendo.Id) -> bool {
		data := nendo.element(id)
		if !testing.expect(t, data.found, "dispatch target exists") {return false}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		return testing.expect(t, nendo.pointer_over(id), "dispatch target is reachable")
	}
	text_of :: proc(commands: []nendo.Render_Command) -> string {
		text := make([dynamic]u8, context.temp_allocator)
		for command in commands {
			if command.kind != .Text {continue}
			data := command.text.text
			append(&text, data)
			append(&text, ' ')
		}
		return string(text[:])
	}

	// Exercise the real row-menu action, not a direct call to the opener.
	for count in ([]int{0, 1, 5, 6}) {
		clear(&ui.prefs.folders)
		for i in 0 ..< count {append(&ui.prefs.folders, fmt.aprintf("Folder %d", i))}
		ui.folder_open = false
		ui.row_menu, ui.row_menu_x, ui.row_menu_y = 0, 100, 80
		for _ in 0 ..< 3 {frame(&ui)}
		if !click(t, nendo.id("RowFolder")) {return}
		// A menu row acts only when the press also landed on it.
		menu_press = {}
		forced_press = true
		build_layout(&ui, 0)
		forced_press = false
		forced_release = true
		handle_row_menu(&ui, nil)
		forced_release = false
		testing.expect(t, ui.folder_open)
		testing.expect_value(t, ui.folder_mode, Folder_Mode.Move)
		testing.expect_value(t, ui.folder_gid, "offline-chat")
		testing.expect_value(t, ui.focus == .Folder, count > 5)
		commands: []nendo.Render_Command
		for _ in 0 ..< 3 {commands = frame(&ui)}
		text := text_of(commands)
		testing.expect_value(t, nendo.element(nendo.id("FolderSearchBox")).found, count > 5)
		testing.expect_value(t, strings.contains(text, "You have no folders yet."), count == 0)
		testing.expect(t, strings.contains(text, "Unfiled"))
		testing.expect(t, nendo.element(nendo.id("FolderNew")).found)
		if count == 0 {
			if path := os.get_env("WN_FOLDER_CAPTURE", context.temp_allocator); path != "" {
				rl.BeginDrawing()
				draw_frame(commands)
				rl.TakeScreenshot(strings.clone_to_cstring(path, context.temp_allocator))
				rl.EndDrawing()
			}
		}
		// Typing must not activate a hidden filter or the underlying composer.

		text_field_live = false
		rl.PushChar('z')
		handle_folder_modal(&ui, nil)

		testing.expect_value(t, string(ui.folder_search[:]), count > 5 ? "z" : "")
		testing.expect_value(t, len(ui.compose), 0)
		testing.expect_value(t, text_field_live, count > 5)
		for rl.GetCharPressed() != 0 {}
		// A zero-match search still retains its field and Unfiled destination.
		if count > 5 {
			commands = frame(&ui)
			testing.expect(t, nendo.element(nendo.id("FolderSearchBox")).found)
			testing.expect(t, strings.contains(text_of(commands), "No folders match your search."))
			testing.expect(t, nendo.element(nendo.id("FolderDestination", u32(count))).found)
		} else {
			// Stale text must not hide destinations when the list is too short.
			ed_set(&ui, &ui.folder_search, "stale search")
			commands = frame(&ui)
			for i in 0 ..< count {
				testing.expect(t, nendo.element(nendo.id("FolderDestination", u32(i))).found)
			}
		}
		if !click(t, nendo.id("FolderNew")) {return}
		forced_release = true
		handle_folder_modal(&ui, nil)
		forced_release = false
		testing.expect_value(t, ui.folder_mode, Folder_Mode.Create)
		testing.expect_value(t, ui.focus, Focus.Folder)
		for _ in 0 ..< 3 {frame(&ui)}
		testing.expect(t, nendo.element(nendo.id("FolderBox")).found)
		// Cancel must return to the same picker with the appropriate focus.
		if !click(t, nendo.id("FolderCancel")) {return}
		forced_release = true
		handle_folder_modal(&ui, nil)
		forced_release = false
		testing.expect(t, ui.folder_open)
		testing.expect_value(t, ui.folder_mode, Folder_Mode.Move)
		testing.expect_value(t, ui.focus == .Folder, count > 5)
	}
}

@(test)
row_menu_edge_clamp :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Row menu")
	defer rl.CloseWindow()
	UI_ZOOM, UI_SCALE = 1, 1
	init_fonts()
	load_themes()
	apply_theme(0, 0)
	locale := g_prefs != nil ? g_prefs.locale : "en"
	defer set_locale(locale)
	memory: []u8
	init_layout(&memory, 32768, {1024, 700})
	defer delete(memory)
	ui := Ui_State {
		page          = .Chats,
		selected      = -1,
		row_menu      = -1,
		member_menu   = -1,
		audit_scanned = true,
	}
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	ui.account_ref = "offline-fixture"
	append(&ui.chats, Chat_Row_Ui{group_id = "offline-chat", title = "Example chat"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil}
	for language in ([]string{"en", "de", "ja"}) {
		set_locale(language)
		for corner in ([][2]f32{{1020, 696}, {300, 696}, {1020, 100}, {300, 100}}) {
			ui.row_menu = -1
			for _ in 0 ..< 2 {anim_tick(1.0 / 60); build_layout(&ui, 0)}
			ui.row_menu, ui.row_menu_x, ui.row_menu_y = 0, corner.x, corner.y
			anim_tick(1.0 / 60)
			build_layout(&ui, 0)
			first := nendo.element(nendo.id("RowMenu"))
			if !testing.expect(t, first.found) {return}
			want := [2]f32 {
				min(corner.x, 1024 - first.rect.width),
				min(corner.y, 700 - first.rect.height),
			}
			testing.expectf(
				t,
				abs(first.rect.x - want.x) < 1 && abs(first.rect.y - want.y) < 1,
				"%s %v: %v, want %v",
				language,
				corner,
				first.rect,
				want,
			)
			anim_tick(1.0 / 60)
			build_layout(&ui, 0)
			testing.expect_value(t, nendo.element(nendo.id("RowMenu")).rect, first.rect)
		}
	}
}
