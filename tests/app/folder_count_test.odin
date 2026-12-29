package main

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:text/edit"

import "nendo"
import rl "sdlrl"

// Run alone because SDL and nendo own process globals.
@(test)
folder_count_dispatch :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 700, "Folder count")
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
	home, err := os.make_directory_temp("", "wn-folder-count", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(home)
	old_config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	os.set_env("XDG_CONFIG_HOME", home)
	defer {
		if old_config ==
		   "" {os.unset_env("XDG_CONFIG_HOME")} else {os.set_env("XDG_CONFIG_HOME", old_config)}
	}
	ui := Ui_State {
		page             = .Settings,
		selected         = -1,
		settings_section = .Chats,
		row_menu         = -1,
		member_menu      = -1,
		audit_scanned    = true,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	ui.prefs.folders_seeded = true
	ui.account_ref = "offline-fixture"
	ui.chat_folder_reads = {
		members_attempted = true,
		facts_attempted   = {.Mention, .Pending},
	}
	append(&ui.accounts, Account_Row_Ui{name = "Offline fixture"})
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; forced_release = false; text_field_live = false}
	settings_open(&ui, nil, .Chats)

	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		commands := build_layout(ui, 0)
		rebuild := settings_resolve_scroll(ui)
		rebuild = folder_editor_resolve_scroll(ui) || rebuild
		if folder_board_reveal_created(ui) || rebuild {commands = build_layout(ui, 0)}
		return commands
	}
	click :: proc(t: ^testing.T, ui: ^Ui_State, id: nendo.Id, container := "") -> bool {
		for _ in 0 ..< 3 {frame(ui)}
		if container != "" {
			owner := nendo.id(container)
			view := nendo.scroll(owner)
			if view.found {
				box := nendo.element(id).rect
				window := publication_view(owner)
				offset := view.position.y + window.y + (window.height - box.height) / 2 - box.y
				view.position.y = clamp(
					offset,
					min(0, view.viewport.height - view.content.height),
					0,
				)
			}
			frame(ui)
		}
		data := nendo.element(id)
		if !testing.expectf(t, data.found, "%v exists", id.label) {return false}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		if !testing.expectf(
			t,
			nendo.pointer_over(id),
			"%v at %v is reachable",
			id.label,
			b,
		) {return false}
		forced_release = true
		defer forced_release = false
		if settings_sidebar_input(ui, nil) {return true}
		if ui.folder_open {
			handle_folder_modal(ui, nil)
		} else if ui.folder_menu_open {
			handle_folder_navigation(ui)
		} else if !handle_folder_board(ui) {
			handle_settings(ui, nil)
		}
		return true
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
	count_text :: proc(commands: []nendo.Render_Command) -> string {
		box := nendo.element(nendo.id("FolderRuleBox0")).rect
		#reverse for command in commands {
			if command.kind != .Text {continue}
			b := command.rect
			if b.x < box.x ||
			   b.x >= box.x + box.width ||
			   b.y < box.y ||
			   b.y >= box.y + box.height {continue}
			data := command.text.text
			return data
		}
		return ""
	}
	capture :: proc(ui: ^Ui_State, suffix: string) {
		if prefix := os.get_env("WN_FOLDER_COUNT_CAPTURE", context.temp_allocator); prefix != "" {
			commands := frame(ui)
			rl.BeginDrawing()
			draw_frame(commands)
			rl.TakeScreenshot(
				strings.clone_to_cstring(
					fmt.tprintf("%s-%s.png", prefix, suffix),
					context.temp_allocator,
				),
			)
			rl.EndDrawing()
		}
	}

	frame(&ui)
	testing.expect(t, !nendo.element(nendo.id("FolderBoard")).found, "Chats has no folder board")
	settings_test_point(nendo.id("SettingsNav", u32(Settings_Section.Folders)))
	settings_test_release(&ui)
	if !testing.expect_value(t, ui.settings_section, Settings_Section.Folders) {return}
	frame(&ui)
	testing.expect(
		t,
		!nendo.element(nendo.id("SettingsBack")).found,
		"The sidebar replaces Back on desktop",
	)
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	ed_set(&ui, &ui.folder_input, "Unsaved folder")
	if !click(t, &ui, nendo.id("SettingsNav", u32(Settings_Section.Chats))) {return}
	if !testing.expect_value(t, ui.settings_section, Settings_Section.Chats) {return}
	testing.expect(t, !ui.folder_open && len(ui.prefs.folders) == 0)
	if !click(t, &ui, nendo.id("SettingsNav", u32(Settings_Section.Folders))) {return}
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	run_command(&ui, nil, .Goto_Archive)
	if !testing.expect_value(t, ui.page, Page.Archived) {return}
	frame(&ui)
	testing.expect(t, !ui.folder_open)
	testing.expect(t, !nendo.element(nendo.id("FolderModal")).found)
	settings_open(&ui, nil, .Folders)
	capture(&ui, "page")
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	testing.expect(t, ui.folder_open)
	capture(&ui, "new")
	body := "SettingsPage"
	ed_set(&ui, &ui.folder_input, "Small chats")
	if !click(t, &ui, nendo.id("FolderAdvancedOpen"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleAdd"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleKind", 0), body) {return}
	if !click(
		t,
		&ui,
		nendo.id(fmt.tprintf("FolderRulePick%d", int(Folder_Rule_Kind.Fewer_Than))),
	) {return}
	testing.expect_value(t, ui.folder_rules[0].kind, Folder_Rule_Kind.Fewer_Than)
	commands := frame(&ui)
	example :: "Example: fewer than 2 people."
	testing.expect_value(t, count_text(commands), "Number")
	testing.expect(t, strings.contains(text_of(commands), example))
	capture(&ui, "example")

	for value in ([]string{"0", "1", "-1", "1.5", "nope"}) {
		ed_set(&ui, &ui.folder_rules[0].input, "")
		for ch in value {rl.PushChar(ch)}
		handle_folder_modal(&ui, nil)
		testing.expect_value(t, string(ui.folder_rules[0].input[:]), value)
		if !click(t, &ui, nendo.id("FolderSave")) {return}
		if !testing.expect_value(t, ui.folder_edit_page, Folder_Edit_Page.Form) {return}
		if !click(t, &ui, nendo.id("FolderSave")) {return}
		if !testing.expect(t, ui.folder_open, "invalid count must keep editor open") {return}
		testing.expect_value(t, ui.folder_edit_page, Folder_Edit_Page.Rules)
		testing.expect_value(t, len(ui.prefs.folders), 0)
		testing.expect_value(t, ui.focus, Focus.FolderRule)
		commands = frame(&ui)
		error :=
			value == "0" || value == "1" ? "Enter at least 2 people. Counts include you." : "Enter the number of people as a whole number and try again."
		testing.expect(
			t,
			strings.contains(text_of(commands), error),
			"specific validation is visible",
		)
		if value == "0" {capture(&ui, "error")}
	}
	ed_set(&ui, &ui.folder_rules[0].input, "2")
	testing.expect(t, !strings.contains(text_of(frame(&ui)), example))
	capture(&ui, "filled")
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	testing.expect(t, !ui.folder_open)
	testing.expect_value(t, ui.prefs.folder_rules["Small chats"].rules[0].count, 2)

	// The sibling rule can meaningfully match every chat with more than zero people.
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	ed_set(&ui, &ui.folder_input, "All chats")
	if !click(t, &ui, nendo.id("FolderAdvancedOpen"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleAdd"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleKind", 0), body) {return}
	if !click(
		t,
		&ui,
		nendo.id(fmt.tprintf("FolderRulePick%d", int(Folder_Rule_Kind.More_Than))),
	) {return}
	testing.expect(t, !strings.contains(text_of(frame(&ui)), example))
	ed_set(&ui, &ui.folder_rules[0].input, "0")
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	testing.expect(t, !ui.folder_open)
	testing.expect_value(t, ui.prefs.folder_rules["All chats"].rules[0].count, 0)

	// An excluded group in Any must not veto an unread Studio chat.
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	ed_set(&ui, &ui.folder_input, "Nested")
	if !click(t, &ui, nendo.id("FolderAppearanceOpen"), body) {return}
	capture(&ui, "appearance")
	if !click(t, &ui, nendo.id("FolderSort", u32(Folder_Sort.Name)), body) {return}
	ed_set(&ui, &ui.folder_color_input, "#23")
	if !click(t, &ui, nendo.id("FolderClose")) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	if !testing.expect_value(t, ui.folder_edit_page, Folder_Edit_Page.Appearance) {return}
	frame(&ui)
	testing.expect(t, fully_in_scroll_view(nendo.id(body), nendo.id("FolderColorBox")))
	ed_set(&ui, &ui.folder_color_input, "#2375C6")
	if !click(t, &ui, nendo.id("FolderClose")) {return}
	if !click(t, &ui, nendo.id("FolderAdvancedOpen"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleAdd"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleKind", 0), body) {return}
	if !click(
		t,
		&ui,
		nendo.id(fmt.tprintf("FolderRulePick%d", int(Folder_Rule_Kind.Unread))),
	) {return}
	if !click(t, &ui, nendo.id("FolderGroupAdd"), body) {return}
	if !click(t, &ui, nendo.id("FolderMatchAny"), body) {return}
	if !click(t, &ui, nendo.id("FolderMatchAny1"), body) {return}
	if !click(t, &ui, nendo.id("FolderExclude1"), body) {return}
	if !click(t, &ui, nendo.id("FolderRuleAdd1"), body) {return}
	ed_set(&ui, &ui.folder_rules[2].input, "Studio")
	if !click(t, &ui, nendo.id("FolderRuleAdd1"), body) {return}
	ed_set(&ui, &ui.folder_rules[3].input, "Workshop")
	if !click(t, &ui, nendo.id("FolderGroupAdd1"), body) {return}
	if !click(t, &ui, nendo.id("FolderExclude4"), body) {return}
	frame(&ui)
	scroll_into_view(nendo.id(body), nendo.id("FolderGroupHead", 1))
	capture(&ui, "nested")
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}

	reopened: Ui_State
	load_settings(&reopened, .Preferences)
	testing.expect_value(t, reopened.prefs.folder_sorts["Nested"], Folder_Sort.Name)
	testing.expect_value(t, reopened.prefs.folder_colors["Nested"], u32(0x2375C6))
	folder_rules_load(&reopened, "Nested")
	set, bad, why := folder_rules_parse(&reopened)
	defer folder_rules_free(set)
	if !testing.expect(t, bad == -1, why) {return}
	testing.expect(t, len(reopened.folder_rules) == 4, "empty nested group was saved")
	testing.expect(t, folder_rules_match(set, Chat_Facts{title = "studio", unread = true}))
	testing.expect(t, !folder_rules_match(set, Chat_Facts{title = "studio"}))
	testing.expect(t, !folder_rules_match(set, Chat_Facts{title = "workshop"}))
	testing.expect(t, folder_rules_match(set, Chat_Facts{title = "elsewhere"}))

	append(
		&ui.chats,
		Chat_Row_Ui{group_id = "design", title = "Design studio"},
		Chat_Row_Ui{group_id = "workshop", title = "Weekend workshop"},
		Chat_Row_Ui{group_id = "neighbors", title = "Neighbors"},
	)
	defer delete(ui.chats)
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	ed_set(&ui, &ui.folder_input, "Mentioned chats")
	append(&ui.folder_rules, Folder_Rule_Draft{kind = .Unread_Mention})
	ui.chat_folder_reads.facts_attempted -= {.Mention}
	if !click(t, &ui, nendo.id("FolderIncludeOpen")) {return}
	commands = frame(&ui)
	testing.expect(t, strings.contains(text_of(commands), "Loading automatic matches"))
	chat_id := nendo.id("design").id
	testing.expect(t, !nendo.element(nendo.id("FolderIncludeOff", chat_id)).found)
	ui.chat_folder_reads.facts_attempted += {.Mention}
	ui.chat_folder_reads.facts_failed += {.Mention}
	if !click(t, &ui, nendo.id("FolderIncludeRetry")) {return}
	commands = frame(&ui)
	testing.expect(t, strings.contains(text_of(commands), "Loading automatic matches"))
	ui.chats[0].unread = 1
	ui.chats[0].unread_mention = true
	ui.chat_folder_reads.facts_attempted += {.Mention}
	ui.chat_folder_reads.facts_failed -= {.Mention}
	ui.archive_folder_reads = {
		facts_attempted = {.Mention},
		facts_failed    = {.Mention},
	}
	if !click(t, &ui, nendo.id("FolderIncludeOn", chat_id)) {return}
	if !click(t, &ui, nendo.id("FolderIncludeOff", chat_id)) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	ui.chats[0].unread = 0
	ui.chats[0].unread_mention = false
	testing.expect(t, !folder_member(&ui, "Mentioned chats", &ui.chats[0], folder_lookup(&ui)))
	append(&ui.archived, Chat_Row_Ui{group_id = "past", title = "Past chat", archived = true})
	defer delete(ui.archived)
	folder_place(&ui, "design", "Small chats")
	folder_place(&ui, "workshop", "")
	ui.toast_until = 0
	settings_open(&ui, nil, .Folders)
	capture(&ui, "board")
	if !click(t, &ui, nendo.id("BoardHead", 0)) {return}
	testing.expect(t, ui.folder_open && ui.folder_rename == 0, "Folder header opens its editor")
	if !click(t, &ui, nendo.id("FolderIncludeOpen")) {return}
	commands = frame(&ui)
	testing.expect(t, strings.contains(text_of(commands), "Loading automatic matches"))
	ui.archive_folder_reads = {
		members_attempted = true,
		members_failed    = true,
	}
	if !click(t, &ui, nendo.id("FolderIncludeRetry")) {return}
	commands = frame(&ui)
	testing.expect(t, strings.contains(text_of(commands), "Loading automatic matches"))
	ui.archive_folder_reads = ui.chat_folder_reads
	if !click(t, &ui, nendo.id("FolderIncludeOff", nendo.id("past").id)) {return}
	capture(&ui, "included")
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	testing.expect(t, ui.folder_open && ui.folder_edit_page == .Form)
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	testing.expect(t, folder_member(&ui, "Small chats", &ui.archived[0], folder_lookup(&ui)))
	if !click(t, &ui, nendo.id("BoardMenu", 0)) {return}
	if !click(t, &ui, nendo.id("FolderMenuEdit")) {return}
	testing.expect(t, ui.folder_open && ui.folder_rename == 0, "Overflow can edit the folder")
	if !click(t, &ui, nendo.id("FolderClose")) {return}
	folder_unplace(&ui, "workshop")

	for i in 0 ..< 12 {append(&ui.prefs.folders, fmt.tprintf("Folder %d", i + 1))}
	at := len(ui.prefs.folders)
	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	ed_set(&ui, &ui.folder_input, "New at the bottom")
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	for _ in 0 ..< 3 {frame(&ui)}
	page := nendo.id("SettingsPage")
	header := nendo.id("BoardHead", u32(at))
	if !testing.expect(t, fully_in_scroll_view(page, header), "New folder is revealed") {return}
	capture(&ui, "scrolled")
	before := nendo.scroll(page).position.y
	view := nendo.element(page).rect
	box := nendo.element(nendo.id("BoardGrip", u32(at))).rect
	test_pointer_on = true
	defer test_pointer_on = false
	test_pointer = {box.x + box.width / 2, box.y + box.height / 2}
	nendo.set_pointer(transmute(nendo.Vector2)test_pointer, .Down)
	rl.PushMouseButton(.LEFT, true)
	handle_folder_board(&ui)
	test_pointer.y = view.y + 1
	handle_folder_board(&ui)
	testing.expect(
		t,
		nendo.scroll(page).position.y > before,
		"Dragging at the edge scrolls the page",
	)
	frame(&ui)
	preceding := nendo.element(nendo.id("BoardHead", u32(at - 1))).rect
	test_pointer.y = preceding.y + 2
	rl.PushMouseButton(.LEFT, false)
	handle_folder_board(&ui)
	test_pointer_on = false
	testing.expect_value(t, ui.prefs.folders[at - 1], "New at the bottom")

	rl.SetWindowSize(390, 650)
	nendo.set_dimensions({390, 650})
	settings_open(&ui, nil, .Folders)
	capture(&ui, "compact")
	if !click(t, &ui, nendo.id("SettingsBack")) {return}
	if !testing.expect_value(t, ui.settings_section, Settings_Section.Home) {return}
	if !click(
		t,
		&ui,
		nendo.id("SettingsNav", u32(Settings_Section.Folders)),
		"SettingsPage",
	) {return}
	if !click(t, &ui, nendo.id("BoardHead", 0), "SettingsPage") {return}
	testing.expect(
		t,
		ui.folder_open && ui.folder_rename == 0,
		"Folder header stays usable on compact layouts",
	)
	capture(&ui, "edit-compact")
	testing.expect(
		t,
		nendo.scroll(nendo.id(body)).found && !nendo.scroll(nendo.id("FolderEditorBody")).found,
	)
	if !click(t, &ui, nendo.id("FolderClose")) {return}
	if !click(t, &ui, nendo.id("SettingsFolderRestore"), "SettingsPage") {return}
	testing.expect(t, !folder_defaults_missing(ui.prefs), "Restore reinstates every default")
	for name in ui.prefs.folders {testing.expect(t, name != "Archived")}

	if !click(t, &ui, nendo.id("SettingsFolderNew")) {return}
	ed_set(&ui, &ui.folder_input, "Past projects")
	append(&ui.archived, Chat_Row_Ui{group_id = "old", title = "Old chat", archived = true})
	forced_press = true
	keyword_focused := click(t, &ui, nendo.id("FolderQuickKeyword"), body)
	forced_press = false
	text_drag = nil
	if !keyword_focused {return}
	for ch in "past" {rl.PushChar(ch)}
	handle_folder_modal(&ui, nil)
	if !click(t, &ui, nendo.id("FolderQuickRule", u32(Folder_Rule_Kind.All_Active)), body) {return}
	if !click(t, &ui, nendo.id("FolderQuickRule", u32(Folder_Rule_Kind.Archived)), body) {return}
	if !click(t, &ui, nendo.id("FolderSave")) {return}
	if !testing.expect(t, !ui.folder_open, "Create commits the keyword and archive rule") {return}
	lookup := folder_lookup(&ui)
	testing.expect(t, folder_member(&ui, "Past projects", &ui.archived[0], lookup))
	testing.expect(t, !folder_member(&ui, "Past projects", &ui.archived[1], lookup))
	testing.expect(t, !folder_member(&ui, "Past projects", &ui.chats[0], lookup))
}
