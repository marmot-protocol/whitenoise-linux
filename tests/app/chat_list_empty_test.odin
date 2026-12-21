package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"

@(test)
archived_inbox_boundary :: proc(t: ^testing.T) {
	sync.lock(&nendo_test_mutex)
	defer sync.unlock(&nendo_test_mutex)
	context.allocator = runtime.default_context().allocator
	defer profile_session_clear()
	ui := Ui_State{}
	defer {
		for chat in ui.chats {chat_free(chat)}
		delete(ui.chats)
		delete(ui.prefs.pinned)
	}
	row := marmot.Presented_Chat_Row {
		row = {
			group_id_hex = "archived",
			archived = true,
			conversation_kind = .GROUP,
			unread_count = 2,
		},
	}
	append(&ui.chats, row_to_ui(nil, &row, "account", nil, nil, nil))
	append(
		&ui.chats,
		chat_clone(Chat_Row_Ui{group_id = "active", conversation_kind = .GROUP, unread = 1}),
	)
	ui.prefs.pinned["archived"] = true
	folder_restore_defaults(&ui)
	for preset in ([]Folder_Default{.Chats, .Unread, .Groups}) {
		ui.chat_folder = ui.prefs.folder_defaults[preset]
		rows, total := inbox_filter_rows(&ui, folder_lookup(&ui))
		testing.expect_value(t, total, 1)
		testing.expect(t, len(rows) == 1 && rows[0].key == "active")
	}
}

@(test)
inbox_filter_boundaries :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	ui := Ui_State{}
	defer delete(ui.chats)
	defer delete(ui.sidebar_filter)
	defer delete(ui.prefs.unread_ids)
	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "dm", title = "Alex", conversation_kind = .DIRECT, unread = 2},
		Chat_Row_Ui{group_id = "pair", title = "Project", conversation_kind = .GROUP},
		Chat_Row_Ui{group_id = "group", title = "Team", conversation_kind = .GROUP, unread = 1},
		Chat_Row_Ui {
			group_id = "archive",
			title = "Archived",
			conversation_kind = .GROUP,
			search_only = true,
		},
	)
	ui.prefs.unread_ids["pair"] = true
	folder_restore_defaults(&ui)

	rows, total := inbox_filter_rows(&ui, {})
	testing.expect_value(t, total, 3)
	testing.expect(t, len(rows) == 3 && rows[0].key == "dm" && rows[1].key == "pair" && rows[2].key == "group")

	ui.chat_folder = ui.prefs.folder_defaults[.Groups]
	rows, _ = inbox_filter_rows(&ui, folder_lookup(&ui))
	testing.expect(t, len(rows) == 2 && rows[0].key == "pair" && rows[1].key == "group")

	append(&ui.sidebar_filter, "project")
	rows, _ = inbox_filter_rows(&ui, folder_lookup(&ui))
	testing.expect(t, len(rows) == 1 && rows[0].key == "pair")

	clear(&ui.sidebar_filter)
	ui.chat_folder = ui.prefs.folder_defaults[.Unread]
	rows, _ = inbox_filter_rows(&ui, folder_lookup(&ui))
	testing.expect(t, len(rows) == 3)
	delete_key(&ui.prefs.unread_ids, "pair")
	rows, _ = inbox_filter_rows(&ui, folder_lookup(&ui))
	testing.expect(t, len(rows) == 2 && rows[0].key == "dm" && rows[1].key == "group")

	ui.chat_folder = ui.prefs.folder_defaults[.Groups]
	append(&ui.sidebar_filter, "alex")
	ui.filter_hits = make([dynamic]bool, len(ui.chats))
	defer delete(ui.filter_hits)
	ui.filter_hits[2] = true
	rows, _ = inbox_filter_rows(&ui, folder_lookup(&ui))
	testing.expect(t, len(rows) == 1 && rows[0].key == "group")
}

@(test)
link_previews_require_opt_in :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home, err := os.make_directory_temp("", "wn-preview-settings", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	old_home := settings_test_dir
	settings_test_dir = home
	defer settings_test_dir = old_home
	ui: Ui_State
	load_settings(&ui, .Preferences)
	testing.expect(t, !ui.prefs.link_previews, "Fresh settings must not allow previews")
	testing.expect(t, !ui.prefs.auto_load_gifs, "Fresh settings must not auto-load GIFs")
	os.make_directory(strings.trim_suffix(settings_path(), "/settings.json"))
	legacy := `{"prefs":{"zoom_pct":100,"disable_link_previews":false}}`
	if !testing.expect_value(t, os.write_entire_file(settings_path(), transmute([]u8)legacy), nil) {return}
	load_settings(&ui, .Preferences)
	testing.expect(t, !ui.prefs.link_previews, "The old stored default is not an opt-in")
	testing.expect(t, !ui.prefs.auto_load_gifs, "The old stored default must not auto-load GIFs")
	for preview in ([]bool{false, true}) {
		previous := `{"prefs":{"zoom_pct":100,"link_previews":false}}`
		if preview {
			previous = `{"prefs":{"zoom_pct":100,"link_previews":true}}`
		}
		if !testing.expect_value(t, os.write_entire_file(settings_path(), transmute([]u8)previous), nil) {return}
		load_settings(&ui, .Preferences)
		testing.expect_value(t, ui.prefs.auto_load_gifs, preview)
		ui.prefs.auto_load_gifs = !preview
		save_settings(&ui)
		reopened: Ui_State
		load_settings(&reopened, .Preferences)
		testing.expect_value(t, reopened.prefs.link_previews, preview)
		testing.expect_value(t, reopened.prefs.auto_load_gifs, !preview)
	}
}

@(test)
folder_presets_and_overlap :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	home, err := os.make_directory_temp("", "wn-folder-presets", context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	defer os.remove_all(home)
	old_home := settings_test_dir
	settings_test_dir = home
	defer settings_test_dir = old_home
	ui: Ui_State
	append(&ui.prefs.folders, "Chats", "Work")
	folder_restore_defaults(&ui)
	active, unread := ui.prefs.folder_defaults[.Chats], ui.prefs.folder_defaults[.Unread]
	testing.expect_value(t, len(ui.prefs.folders), 5)
	testing.expect(t, active != "Chats", "Restoring defaults must not replace a custom folder")
	append(&ui.chats, Chat_Row_Ui{group_id = "live", unread = 1})
	append(&ui.archived, Chat_Row_Ui{group_id = "past", archived = true})
	lookup := folder_lookup(&ui)
	testing.expect(t, folder_member(&ui, active, &ui.chats[0], lookup))
	testing.expect(t, folder_member(&ui, unread, &ui.chats[0], lookup))
	testing.expect(t, !folder_member(&ui, active, &ui.archived[0], lookup))
	included, excluded := make(map[string]bool), make(map[string]bool)
	included["live"], included["past"] = true, true
	excluded[strings.clone("live")] = true
	ui.prefs.folder_includes["Work"] = included
	ui.prefs.folder_excludes[strings.clone(unread)] = excluded
	lookup = folder_lookup(&ui)
	testing.expect(t, !folder_member(&ui, unread, &ui.chats[0], lookup))
	ui.chat_folder = "Work"
	rows, _ := inbox_filter_rows(&ui, lookup)
	if testing.expect_value(t, len(rows), 2) {
		testing.expect(t, rows[0].key == "live" && rows[1].key == "past")
	}
	ui.prefs.folder_descriptions[active] = "Retained edit"
	ui.prefs.zoom_pct = 100
	for name, i in ui.prefs.folders {
		if name == unread {
			delete_folder(&ui, i)
			break
		}
	}
	testing.expect(t, folder_defaults_missing(ui.prefs))
	testing.expect(t, folder_restore_defaults(&ui))
	testing.expect(t, !folder_restore_defaults(&ui), "Restore is idempotent")
	testing.expect_value(t, ui.prefs.folder_descriptions[active], "Retained edit")
	save_settings(&ui)
	loaded: Ui_State
	load_settings(&loaded, .Preferences)
	testing.expect_value(t, loaded.prefs.folder_defaults[.Chats], active)
	restored := loaded.prefs.folder_includes["Work"]
	testing.expect(t, restored["past"])
}
