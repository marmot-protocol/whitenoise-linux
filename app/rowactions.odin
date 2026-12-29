// Chat-list row actions: the right-click menu on a rail row (pin,
// mute, mark read/unread, folders, export) plus the folder modal and
// the rail ordering and folder navigation they drive.
//
// Pins and manual unread reminders live in Prefs, keyed by group id.
// Mute is MDK's synced chat mute (chat_notify_mode_choose in notify.odin).
package main

import "core:fmt"
import "core:strings"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"


Folder_Mode :: enum {
	Move,
	Create,
	Edit,
}

FOLDER_MARMOT_ICON :: 48
FOLDER_ICONS := [49]string {
	ICON_FOLDER,
	ICON_CODE,
	ICON_PEOPLE,
	ICON_STAR,
	ICON_CHATS,
	ICON_LOCK,
	"\uf0b1",
	"\uf015",
	"\uf004",
	"\uf02d",
	"\uf073",
	"\uf072",
	"\uf001",
	"\uf03e",
	"\uf008",
	"\uf11b",
	"\uf07a",
	"\uf0f5",
	"\uf0f4",
	"\uf21e",
	"\uf0eb",
	"\uf1ea",
	"\uf0c3",
	"\uf06c",
	"\uf1b0",
	"\uf0d6",
	"\uf0ae",
	"\uf046",
	"\uf0e0",
	"\uf0f3",
	"\uf132",
	"\uf084",
	"\uf0ac",
	"\uf041",
	"\uf0ad",
	"\uf1fc",
	"\uf030",
	"\uf019",
	"\uf187",
	"\uf08d",
	"\uf1cd",
	"\uf0c1",
	"\uf0c2",
	"\uf135",
	"\uf024",
	"\uf06b",
	"\uf091",
	"\uf108",
	"", // Marmot uses the bundled artwork instead of a font glyph.
}
FOLDER_ICON_NAMES := [49]string {
	N_("Folder"),
	N_("Code"),
	N_("People"),
	N_("Favorites"),
	N_("Conversations"),
	N_("Private"),
	N_("Work"),
	N_("Home"),
	N_("Family"),
	N_("Study"),
	N_("Calendar"),
	N_("Travel"),
	N_("Music"),
	N_("Photos"),
	N_("Videos"),
	N_("Games"),
	N_("Shopping"),
	N_("Food"),
	N_("Coffee"),
	N_("Fitness"),
	N_("Ideas"),
	N_("News"),
	N_("Science"),
	N_("Nature"),
	N_("Pets"),
	N_("Money"),
	N_("Projects"),
	N_("Tasks"),
	N_("Email"),
	N_("Notifications"),
	N_("Security"),
	N_("Keys"),
	N_("World"),
	N_("Location"),
	N_("Tools"),
	N_("Design"),
	N_("Camera"),
	N_("Downloads"),
	N_("Archive"),
	N_("Pinned"),
	N_("Support"),
	N_("Links"),
	N_("Cloud"),
	N_("Rocket"),
	N_("Flag"),
	N_("Gift"),
	N_("Trophy"),
	N_("Monitor"),
	N_("Marmot"),
}

FOLDER_COLORS := [12]u32 {
	0xEF6B73,
	0xF59E62,
	0xE5B85C,
	0xE8D86B,
	0xA7CE67,
	0x65C890,
	0x62C9B8,
	0x63C9DF,
	0x76A6F0,
	0xA993EF,
	0xE994C4,
	0xA6ADB8,
}
FOLDER_COLOR_NAMES := [12]string {
	N_("Red"),
	N_("Orange"),
	N_("Amber"),
	N_("Yellow"),
	N_("Lime"),
	N_("Green"),
	N_("Teal"),
	N_("Cyan"),
	N_("Blue"),
	N_("Violet"),
	N_("Pink"),
	N_("Gray"),
}

@(private = "file")
folder_rgb :: proc(rgb: u32) -> nendo.Color {
	return {f32((rgb >> 16) & 0xff), f32((rgb >> 8) & 0xff), f32(rgb & 0xff), 255}
}

folder_color :: proc(ui: ^Ui_State, name: string) -> nendo.Color {
	if name != "" {
		if rgb, ok := ui.prefs.folder_colors[name]; ok {return folder_rgb(rgb)}
	}
	return ACCENT
}

// Blank selects the theme default; zero is a valid custom RGB value.
@(private = "file")
folder_color_draft :: proc(ui: ^Ui_State) -> (rgb: u32, custom, valid: bool) {
	text := strings.trim_space(string(ui.folder_color_input[:]))
	if text == "" {return 0, false, true}
	if len(text) != 7 || text[0] != '#' {return 0, true, false}
	for c in text[1:] {
		digit: u32
		switch {
		case c >= '0' && c <= '9':
			digit = u32(c - '0')
		case c >= 'a' && c <= 'f':
			digit = u32(c - 'a') + 10
		case c >= 'A' && c <= 'F':
			digit = u32(c - 'A') + 10
		case:
			return 0, true, false
		}
		rgb = (rgb << 4) | digit
	}
	return rgb, true, true
}

folder_icon :: proc(ui: ^Ui_State, name: string, size: u16) {
	index := name == "" ? 0 : clamp(ui.prefs.folder_icons[name], 0, len(FOLDER_ICONS) - 1)
	folder_icon_draw(index, size, folder_color(ui, name))
}

@(private = "file")
folder_icon_draw :: proc(index: int, size: u16, color: nendo.Color) {
	index := clamp(index, 0, len(FOLDER_ICONS) - 1)
	if index != FOLDER_MARMOT_ICON {
		nendo.text(FOLDER_ICONS[index], {font = FONT_ICON, size = size, color = color})
		return
	}
	if nendo.box(nendo.id_local("FolderMarmot"))(
	{
		width = nendo.fixed(f32(size) + 4),
		height = nendo.fixed(f32(size) + 4),
		image = builtin_tex_by_code("marmot"),
		color = fade(color, 0.2),
		radius = rr(4),
		border = {color = color, width = bw()},
	},
	) {}
}
// Flip a group id in a local set; returns the new state. The removed
// key's clone is left to the process, like the other local sets here.
toggle_flag :: proc(set: ^map[string]bool, group_id: string) -> bool {
	if set[group_id] {
		delete_key(set, group_id)
		return false
	}
	set[strings.clone(group_id)] = true
	return true
}

// Right-click menu for a rail row.
// The row a menu was opened on. It outlives the close (which sets the
// index to -1), so the menu can finish animating out over the chat it
// belongs to.
row_menu_shown: int

// The row the menu is showing, live while open and remembered while it
// closes.
row_menu_index :: proc(ui: ^Ui_State) -> int {
	if ui.row_menu >= 0 {
		row_menu_shown = ui.row_menu
	}
	return row_menu_shown
}

@(private)
can_delete_local_copy :: proc(ui: ^Ui_State, chat: Chat_Row_Ui) -> bool {
	if ui == nil || ui.account_ref == "" || chat.group_id == "" || chat.pending {return false}
	// One Notes row can represent several groups. Its settings name the scope.
	if notes_have_group(ui, chat.group_id) || notes_unverified(ui, chat.group_id) {return false}
	for action in ui.undo_actions {
		if action.account == ui.account_ref && action.group == chat.group_id {return false}
	}
	return !account_departing(ui.account_ref) && !account_revoked(ui, ui.account_ref) &&
	       !conversation_deleting(ui.account_ref, chat.group_id)
}

@(private)
ask_delete_local_copy :: proc(ui: ^Ui_State, chat: Chat_Row_Ui) {
	if !can_delete_local_copy(ui, chat) {return}
	confirm_ask(ui, .Delete_Local_Copy, chat.group_id, chat.title != "" ? chat.title : chat.group_id)
}

chat_row_menu :: proc(ui: ^Ui_State) {
	index := row_menu_index(ui)
	if index < 0 || index >= len(ui.chats) {return}
	chat := &ui.chats[index]
	key := chat.group_id

	width := fit_w(single_pane() ? 280 : 230)
	height := modal_h(tap_size() ? 412 : 320)
	if data := nendo.element(nendo.id("RowMenu")); data.found {
		width = min(fit_w(560), max(width, data.rect.width))
		height = min(modal_h(560), max(height, data.rect.height))
	}
	x, y := panel_pos(ui.row_menu_x, ui.row_menu_y, width, height)
	defer scrollbar(nendo.id("RowMenu"), 11)
	if nendo.box(nendo.id("RowMenu"))(
	{
		direction = .Column,
		width = single_pane() ? nendo.fixed(f32(rl.GetScreenWidth()) / UI_ZOOM) : nendo.fit(min = 210, max = fit_w(560)),
		height = nendo.fit(max = single_pane() ? sheet_max_h() : modal_h(560)),
		padding = nendo.pad(4),
		gap = 1,
		floating = {
			attach_to = .Root,
			offset = {
				single_pane() ? 0 : x,
				(single_pane() ? -sheet_bottom() : y) + rise(nendo.id("RowMenu")),
			},
			attach = {
				element = single_pane() ? .Left_Bottom : .Left_Top,
				parent = single_pane() ? .Left_Bottom : .Left_Top,
			},
			z = 10,
		},
		color = CARD,
		clip = {y = true, scroll = true},
		radius = rr(10),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		if single_pane() {sheet_title(chat.title)}
		if ui.row_mute_menu {
			ctx_item("MuteHour", ICON_BELL_OFF, tr("Mute for 1 hour"))
			ctx_item("MuteEightHours", ICON_BELL_OFF, tr("Mute for 8 hours"))
			ctx_item("MuteTomorrow", ICON_BELL_OFF, tr("Mute until tomorrow"))
			ctx_item("MuteForever", ICON_BELL_OFF, tr("Mute until you unmute"))
			ctx_item("MuteCancel", ICON_CLOSE, tr("Cancel"))
			return
		}
		if !chat_holds_media(chat^) {
			ctx_item(
				"RowInfo",
				ICON_SETTINGS,
				chat_is_dm(chat^) ? tr("Chat settings") : tr("Group settings"),
			)
		}
		ctx_item("RowPin", ICON_PIN, ui.prefs.pinned[key] ? tr("Unpin") : tr("Pin to top"))
		muted := chat_notify_mode(ui, chat^, notify_now_ms()) == .Nothing
		ctx_item("RowMute", ICON_BELL_OFF, muted ? tr("Unmute") : tr("Mute"))
		if chat.unread > 0 || ui.prefs.unread_ids[key] {
			ctx_item("RowRead", ICON_ENVELOPE_OPEN, tr("Mark read"))
		} else {
			ctx_item("RowUnread", ICON_ENVELOPE, tr("Mark unread"))
		}
		ctx_item("RowFolder", ICON_FOLDER, tr("Move to folder"))
		ctx_item("RowArchive", ICON_ARCHIVE, tr("Archive"))
		if !chat_holds_media(chat^) {
			ctx_item("RowExportHtml", ICON_DOWNLOAD, tr("Export as HTML"))
		}
		ctx_item("RowExportMd", ICON_DOWNLOAD, tr("Export as Markdown"))
		if can_delete_local_copy(ui, chat^) {
			ctx_item("RowDeleteLocal", ICON_TRASH, tr("Delete from this device"), DANGER)
		}
	}
}

// Folder menus float at the root so the rail's scroll clip cannot cut them off.
folder_menu :: proc(ui: ^Ui_State) {
	width: f32 = single_pane() ? fit_w(280) : 210
	index := -1
	for name, i in ui.prefs.folders {
		if name == ui.folder_menu_name {index = i; break}
	}
	settings := ui.page == .Settings
	can_up := settings && index > 0
	can_down := settings && index >= 0 && index + 1 < len(ui.prefs.folders)
	items: f32 = ui.folder_menu_name == "" ? 3 : 2 + f32(int(can_up) + int(can_down))
	height := items * (tap_size() ? 45 : 33) + 7
	if data := nendo.element(nendo.id("FolderMenu")); data.found {
		width = max(width, data.rect.width)
		height = max(height, data.rect.height)
	}
	width, height = min(width, fit_w(560)), min(height, modal_h(560))
	x, y := panel_pos(ui.folder_menu_x - width, ui.folder_menu_y, width, height)
	if nendo.box(nendo.id("FolderMenu"))(
	{
		direction = .Column,
		width = single_pane() ? nendo.fixed(fit_w(280)) : nendo.fit(min = min(210, fit_w(560)), max = fit_w(560)),
		height = nendo.fit(max = modal_h(560)),
		padding = nendo.pad(4),
		gap = 1,
		floating = {attach_to = .Root, offset = {x, y}, z = 10},
		clip = {y = true, scroll = true},
		color = CARD,
		radius = rr(10),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		if ui.folder_menu_name == "" {
			ctx_item("FolderCreate", ICON_FOLDER, tr("New folder"))
			ctx_item("ChatsMenuCommands", ICON_CODE, tr("Command palette"))
			ctx_item("ChatsMenuLock", ICON_LOCK, tr("Lock now"))
		} else {
			ctx_item("FolderMenuEdit", ICON_PENCIL, tr("Edit folder"))
			if can_up {ctx_item("FolderMenuMoveUp", "\uf077", tr("Move up"))}
			if can_down {ctx_item("FolderMenuMoveDown", ICON_DOWN, tr("Move down"))}
			ctx_item("FolderMenuDelete", ICON_TRASH, tr("Delete"), DANGER)
		}
	}
	scrollbar(nendo.id("FolderMenu"), 11)
}

@(private)
folder_menu_at :: proc(ui: ^Ui_State, name: string, anchor: nendo.Id) {
	data := nendo.element(anchor)
	if !data.found {return}
	delete(ui.folder_menu_name)
	ui.folder_menu_name = strings.clone(name)
	ui.folder_menu_x = data.rect.x + data.rect.width
	ui.folder_menu_y = data.rect.y + data.rect.height + 4
	ui.folder_menu_open = true
}

// Capture menu dismissal as well as actions, never passing a release to a chat.
handle_folder_navigation :: proc(ui: ^Ui_State) -> bool {
	if ui.folder_menu_open {
		if rl.IsKeyPressed(.ESCAPE) ||
		   (rl.IsMouseButtonPressed(.RIGHT) && !nendo.pointer_over(nendo.id("FolderMenu"))) {
			ui.folder_menu_open = false
			return true
		}
		if mouse_released() {
			ui.folder_menu_open = false
			if ui.folder_menu_name == "" {
				if nendo.pointer_over(nendo.id("FolderCreate")) {
					open_folder_modal(ui)
				} else if nendo.pointer_over(nendo.id("ChatsMenuCommands")) {
					pal_open_modal(ui)
				} else if nendo.pointer_over(nendo.id("ChatsMenuLock")) {
					lock_now(ui)
				}
			} else {
				for name, i in ui.prefs.folders {
					if name != ui.folder_menu_name {continue}
					if nendo.pointer_over(nendo.id("FolderMenuEdit")) {
						open_folder_modal(ui, rename = i)
					} else if ui.page == .Settings &&
					   i > 0 &&
					   nendo.pointer_over(nendo.id("FolderMenuMoveUp")) {
						ui.prefs.folders[i - 1], ui.prefs.folders[i] =
							ui.prefs.folders[i], ui.prefs.folders[i - 1]
						save_settings(ui)
					} else if ui.page == .Settings &&
					   i + 1 < len(ui.prefs.folders) &&
					   nendo.pointer_over(nendo.id("FolderMenuMoveDown")) {
						ui.prefs.folders[i + 1], ui.prefs.folders[i] =
							ui.prefs.folders[i], ui.prefs.folders[i + 1]
						save_settings(ui)
					} else if nendo.pointer_over(nendo.id("FolderMenuDelete")) {
						confirm_ask(ui, .Delete_Folder, name, folder_label(ui, name))
					}
					break
				}
			}
		}
		return true
	}
	if ui.page != .Chats {return false}
	if clicked("ChatsMenuBtn") {
		folder_menu_at(ui, "", nendo.id("ChatsMenuBtn"))
		return true
	}
	if clicked("ChatGroupNewFolder") {
		open_folder_modal(ui)
		return true
	}
	if clicked("ChatViewBtn") {
		ui.prefs.recent_chats = !ui.prefs.recent_chats
		ui.chat_folder = ""
		inbox_cursor_clear(ui)
		if data := nendo.scroll(nendo.id("ChatList")); data.found {
			data.position.y = 0
		}
		scroll_residual = {}
		save_settings(ui)
		return true
	}
	if !ui.prefs.recent_chats && mouse_released() {
		for i in 0 ..= len(ui.prefs.folders) {
			name := i < len(ui.prefs.folders) ? ui.prefs.folders[i] : ""
			// A nested menu button must win over its section header.
			if i < len(ui.prefs.folders) && nendo.pointer_over(nendo.id("FolderMenuBtn", u32(i))) {
				folder_menu_at(ui, name, nendo.id("FolderMenuBtn", u32(i)))
				return true
			}
			if nendo.pointer_over(nendo.id("FolderHeader", u32(i))) {
				toggle_flag(&ui.prefs.collapsed_folders, name)
				save_settings(ui)
				return true
			}
		}
	}
	return false
}

// A short destination list can be scanned without a filter. Keep this based
// on all folders, not search matches, so a query cannot hide its own field.
@(private)
folder_searchable :: proc(ui: ^Ui_State) -> bool {
	return len(ui.prefs.folders) > 5
}

@(private)
folder_editor_reset_members :: proc(ui: ^Ui_State) {
	for gid in ui.folder_include_changes {delete(gid)}
	clear(&ui.folder_include_changes)
	ui.folder_edit_page = .Form
	ui.folder_edit_reveal = {}
	ui.folder_inline = false
}

@(private = "file")
folder_editor_scroll_id :: proc(ui: ^Ui_State) -> nendo.Id {
	return nendo.id(ui.folder_inline ? "SettingsPage" : "FolderEditorBody")
}

@(private = "file")
folder_editor_reset_scroll :: proc(ui: ^Ui_State, anchor: string = "") {
	ui.folder_edit_reveal = {}
	if anchor != "" {ui.folder_edit_reveal.id = nendo.id(anchor).id}
	if ui.folder_inline {
		ui.settings_anchor = ""
		ui.settings_scroll_pending = anchor == ""
	}
	if ui.folder_mode != .Move {
		if data := nendo.scroll(folder_editor_scroll_id(ui)); data.found {data.position.y = 0}
	}
	scroll_residual = {}
}

@(private)
folder_editor_resolve_scroll :: proc(ui: ^Ui_State) -> bool {
	if ui.folder_edit_reveal.id == 0 || !ui.folder_open {return false}
	owner := folder_editor_scroll_id(ui)
	if !nendo.scroll(owner).found || !nendo.element(ui.folder_edit_reveal).found {return false}
	scroll_into_view(owner, ui.folder_edit_reveal)
	ui.folder_edit_reveal = {}
	return true
}

@(private = "file")
folder_editor_saved_name :: proc(ui: ^Ui_State) -> string {
	if ui.folder_mode == .Edit &&
	   ui.folder_rename >= 0 &&
	   ui.folder_rename < len(ui.prefs.folders) {
		return ui.prefs.folders[ui.folder_rename]
	}
	return ""
}

@(private = "file")
folder_editor_reset_draft :: proc(ui: ^Ui_State) {
	ui.folder_icon = 0
	ui.folder_sort = .Recent
	ed_set(ui, &ui.folder_input, "")
	ed_set(ui, &ui.folder_description, "")
	ed_set(ui, &ui.folder_include_search, "")
	ed_set(ui, &ui.folder_color_input, "")
	folder_editor_reset_members(ui)
}

@(private)
open_folder_modal :: proc(ui: ^Ui_State, gid: string = "", rename: int = -1) {
	delete(ui.folder_gid)
	ui.folder_gid = strings.clone(gid)
	ui.folder_rename = rename
	ui.folder_mode = gid != "" ? .Move : .Create
	ed_set(ui, &ui.folder_search, "")
	folder_editor_reset_draft(ui)
	if rename >= 0 && rename < len(ui.prefs.folders) {
		ui.folder_mode = .Edit
		name := ui.prefs.folders[rename]
		ed_set(ui, &ui.folder_input, folder_label(ui, name))
		ed_set(ui, &ui.folder_description, ui.prefs.folder_descriptions[name])
		ui.folder_icon = clamp(ui.prefs.folder_icons[name], 0, len(FOLDER_ICONS) - 1)
		ui.folder_sort = ui.prefs.folder_sorts[name]
		if rgb, ok := ui.prefs.folder_colors[name]; ok {
			ed_set(ui, &ui.folder_color_input, fmt.tprintf("#%06X", rgb))
		}
	}
	if data := nendo.scroll(nendo.id("FolderList")); data.found {
		data.position.y = 0
	}
	folder_rules_load(ui, folder_editor_saved_name(ui))
	ui.folder_inline =
		ui.page == .Settings && ui.settings_section == .Folders && ui.folder_mode != .Move
	folder_editor_reset_scroll(ui)
	ui.folder_menu_open = false
	ui.folder_open = true
	kb_focus = ""
	ui.focus = ui.folder_mode != .Move || folder_searchable(ui) ? .Folder : .Compose
}

@(private = "file")
FOLDER_DESTINATION_H :: f32(44)

@(private = "file")
folder_destination :: proc(ui: ^Ui_State, name: string, index: int, active: bool) {
	if nendo.box(nendo.id("FolderDestination", u32(index)))(
	{
		width = nendo.grow(),
		height = nendo.fixed(FOLDER_DESTINATION_H),
		padding = {left = 12, right = 12},
		gap = 12,
		align = {y = .Center},
		color = active ? SELECTED : (hovered() ? HOVER : {}),
		radius = rr(9),
	},
	) {
		folder_icon(ui, name, 16)
		if nendo.box(nendo.id("FolderDestinationName", u32(index)))(
		{width = nendo.grow(), clip = {x = true}},
		) {
			// With rules in play, leaving every folder hands the chat to them.
			none := len(ui.prefs.folder_rules) > 0 ? tr("Follow folder rules") : tr("Unfiled")
			nendo.text(
				name == "" ? none : folder_label(ui, name),
				{font = FONT_TITLE, size = 14, color = TEXT, wrap = .None},
			)
		}
		if active {
			nendo.text(ICON_CHECK, {font = FONT_ICON, size = 13, color = ACCENT})
		}
		if hovered() {cursor_raise(.Pointer)}
	}
}

@(private)
folder_action :: proc(id, label: string, primary: bool = false) {
	if nendo.box(nendo.id(id))(
	{
		height = nendo.fixed(tap_size() ? tap_min() : 36),
		padding = {left = 14, right = 14},
		align = {x = .Center, y = .Center},
		color = primary ? (hovered() ? ACCENT_DIM : ACCENT) : (hovered() ? HOVER : ROW_BG),
		radius = rr(9),
		border = kb_focus == id ? kb_ring(primary ? ON_ACCENT : ACCENT) : primary ? {} : nendo.Border{color = FIELD_BORDER, width = bw()},
	},
	) {
		nendo.text(label, {font = FONT_TITLE, size = 13, color = primary ? ON_ACCENT : TEXT_DIM})
		if hovered() {cursor_raise(.Pointer)}
	}
}

@(private = "file")
folder_editor_focus :: proc(ui: ^Ui_State, focus: Focus, id: string) {
	ui.focus = focus
	kb_focus = ""
	scroll_into_view(folder_editor_scroll_id(ui), nendo.id(id))
}

@(private = "file")
folder_editor_field :: proc(
	ui: ^Ui_State,
	id, label, icon: string,
	field: ^[dynamic]u8,
	focus: Focus,
	preview: nendo.Color = {},
) {
	focused := ui.focus == focus
	name := focus == .Folder
	if nendo.box(nendo.id(id))(
	{
		width = nendo.grow(),
		height = nendo.fixed(name ? 56 : settings_tap_size(40)),
		padding = name ? nendo.Padding{left = 16, right = 16} : {left = 12, right = 12},
		gap = name ? 12 : 10,
		align = {y = .Center},
		color = ROW_BG,
		radius = rr(name ? 28 : 9),
		border = !name || focused ? {color = focused ? ACCENT : FIELD_BORDER, width = bw()} : {},
	},
	) {
		if name {
			if nendo.box()({width = nendo.fixed(24), align = {x = .Center, y = .Center}}) {
				folder_icon_draw(ui.folder_icon, 19, preview)
			}
		} else if icon != "" {
			nendo.text(icon, {font = FONT_ICON, size = 13, color = TEXT_LO})
		}
		field_text(ui, id, field, label, focused, name ? 16 : 14, TEXT_LO)
	}
}

@(private = "file")
Folder_Include_Row :: struct {
	chat:     ^Chat_Row_Ui,
	included: bool,
}

@(private = "file")
folder_include_row_id :: proc(gid: string, included: bool) -> nendo.Id {
	return nendo.id(included ? "FolderIncludeOn" : "FolderIncludeOff", nendo.id(gid).id)
}

@(private = "file")
folder_preview_status :: proc(ui: ^Ui_State) -> (label: string, failed: bool) {
	if ui.account_ref == "" {return}
	for job in account_jobs {
		if job.account == ui.account_ref && job.kind == .Read_Archived {
			return tr("Loading your archived chats"), false
		}
	}
	members, facts := folder_draft_reads(ui)
	if folder_reads_missing(ui, members, facts) {return tr("Loading automatic matches"), false}
	for reads in folder_read_sources(ui) {
		if reads == nil {continue}
		failed ||= (members && reads.members_failed) || reads.facts_failed & facts != {}
	}
	if failed {label = tr("Couldn't load automatic matches. Please try again.")}
	return
}

@(private = "file")
folder_editor_membership :: proc(ui: ^Ui_State, set: Folder_Rules) -> Folder_Membership {
	name := folder_editor_saved_name(ui)
	return {
		name = name,
		rules = set,
		includes = ui.prefs.folder_includes[name],
		excludes = ui.prefs.folder_excludes[name],
		archived = folder_rules_include_archive(set),
	}
}

@(private = "file")
folder_editor_members :: proc(ui: ^Ui_State) -> (int, []Folder_Include_Row) {
	context.allocator = context.temp_allocator
	set, _, _ := folder_rules_parse(ui)
	membership := folder_editor_membership(ui, set)
	lookup := folder_editor_lookup(ui, set)
	picking := ui.folder_edit_page == .Chats
	query: string
	if picking {
		query = strings.to_lower(
			strings.trim_space(string(ui.folder_include_search[:])),
			context.temp_allocator,
		)
	}
	// Search already lowercases titles; reuse that text for name rules.
	if query != "" {lookup.needs_name = false}
	rows: [dynamic]Folder_Include_Row
	count := 0
	for source, part in ([2][]Chat_Row_Ui{ui.chats[:], ui.archived[:]}) {
		for &chat in source {
			if !folder_available_chat(&chat, part == 1) {continue}
			title: string
			if query != "" {
				title = strings.to_lower(chat.title, context.temp_allocator)
				if !strings.contains(title, query) {continue}
			}
			included, staged := ui.folder_include_changes[chat.group_id]
			if !staged {
				facts := folder_chat_facts(ui, &chat, lookup)
				if query != "" {facts.title = title}
				included = folder_member_with_facts(
					membership,
					chat.group_id,
					ui.prefs.folder_of[chat.group_id],
					facts,
				)
			}
			if included {count += 1}
			if picking {append(&rows, Folder_Include_Row{chat = &chat, included = included})}
		}
	}
	return count, rows[:]
}

@(private = "file")
FOLDER_EDIT_LINKS := #partial [Folder_Edit_Page]string {
	.Chats      = "FolderIncludeOpen",
	.Rules      = "FolderAdvancedOpen",
	.Appearance = "FolderAppearanceOpen",
}

@(private = "file")
folder_editor_link :: proc(page: Folder_Edit_Page, icon, title: string, detail: string = "") {
	id := FOLDER_EDIT_LINKS[page]
	if nendo.box(nendo.id(id))(
	{
		width = nendo.grow(),
		height = nendo.fit(min = detail != "" ? 72 : 56),
		padding = {left = 16, right = 16, top = 10, bottom = 10},
		gap = 12,
		align = {y = .Center},
		color = hovered() ? HOVER : ROW_BG,
		radius = rr(16),
		border = kb_focus == id ? kb_ring(ACCENT) : {},
	},
	) {
		if nendo.box()({width = nendo.fixed(24), align = {x = .Center, y = .Center}}) {
			nendo.text(icon, {font = FONT_ICON, size = 19, color = TEXT_DIM})
		}
		label := page == .Chats ? nendo.id("FolderIncludeLabel") : nendo.id_local("Label")
		if nendo.box(label)({width = nendo.grow(), direction = .Column, gap = 2}) {
			nendo.text(title, {font = FONT_BODY, size = 16, color = TEXT})
			if detail != "" {
				nendo.text(detail, {font = FONT_BODY, size = 13, color = TEXT_DIM})
			}
		}
		nendo.text("\U000f0142", {font = FONT_ICON, size = 20, color = TEXT_DIM})
		if hovered() {cursor_raise(.Pointer)}
	}
}

@(private = "file")
folder_include_picker :: proc(ui: ^Ui_State) {
	nendo.text(
		tr(
			"Chats added here stay, even if they don't match the rules. Uncheck a chat to keep it out.",
		),
		{font = FONT_BODY, size = 13, color = TEXT_DIM},
	)
	folder_editor_field(
		ui,
		"FolderIncludeSearch",
		tr("Search chats..."),
		ICON_SEARCH,
		&ui.folder_include_search,
		.FolderIncludeSearch,
	)
	if label, failed := folder_preview_status(ui); label != "" {
		nendo.text(label, {font = FONT_BODY, size = 13, color = TEXT_DIM})
		if failed {
			micro_button("FolderIncludeRetry", tr("Try again"))
		} else {
			busy_bar("FolderIncludeProgress")
		}
		return
	}
	_, rows := folder_editor_members(ui)
	if len(rows) == 0 {
		nendo.text(tr("No chats found"), {font = FONT_BODY, size = 13, color = TEXT_DIM})
		return
	}
	height := settings_tap_size(46)
	visible := nendo.virtual_rows(nendo.id("FolderIncludeRows"), len(rows), height, gap = 4)
	for row in rows[visible.first:visible.end] {
		id := folder_include_row_id(row.chat.group_id, row.included)
		if nendo.box(id)(
		{
			width = nendo.grow(),
			height = nendo.fixed(height),
			padding = {left = 10, right = 10},
			gap = 8,
			align = {y = .Center},
			color = row.included ? SELECTED : (hovered() ? HOVER : ROW_BG),
			radius = rr(8),
		},
		) {
			key := row.chat.avatar_key != "" ? row.chat.avatar_key : row.chat.group_id
			avatar("FolderIncludeAvatar", id.id, key, row.chat.title, 28)
			if nendo.box(nendo.id_local("FolderIncludeTitle"))(
			{width = nendo.grow(), clip = {x = true}},
			) {
				nendo.text(
					row.chat.title,
					{font = FONT_TITLE, size = 14, color = TEXT, wrap = .None},
				)
			}
			if nendo.box(nendo.id_local("FolderIncludeCheck"))(
			{
				width = nendo.fixed(20),
				height = nendo.fixed(20),
				align = {x = .Center, y = .Center},
				color = row.included ? ACCENT : {},
				border = {color = row.included ? ACCENT : TEXT_DIM, width = bw()},
				radius = rr(4),
			},
			) {
				if row.included {nendo.text(ICON_CHECK, {font = FONT_ICON, size = 12, color = ON_ACCENT})}
			}
			if hovered() {cursor_raise(.Pointer)}
		}
	}
}

@(private = "file")
folder_editor_form :: proc(ui: ^Ui_State) {
	if nendo.box()({width = nendo.grow(), direction = .Column, gap = 6}) {
		if nendo.box()({padding = {left = 16}}) {
			nendo.text(tr("Folder name"), {font = FONT_BODY, size = 13, color = TEXT_DIM})
		}
		rgb, custom, valid := folder_color_draft(ui)
		folder_editor_field(
			ui,
			"FolderBox",
			tr("e.g. Work"),
			"",
			&ui.folder_input,
			.Folder,
			custom && valid ? folder_rgb(rgb) : TEXT_DIM,
		)
	}
	if nendo.box()({width = nendo.grow(), direction = .Column, gap = 8}) {
		detail, _ := folder_preview_status(ui)
		if detail == "" {
			count, _ := folder_editor_members(ui)
			detail = fmt.tprintf(tr(count == 1 ? N_("%d chat") : N_("%d chats")), count)
		}
		folder_editor_link(.Chats, ICON_COMMENTS, tr("Included chats"), detail)
		if nendo.box()({width = nendo.grow(), padding = {left = 16, right = 16}}) {
			nendo.text(
				tr("Chats added here stay, even if they don't match the rules."),
				{font = FONT_BODY, size = 13, line_height = 17, color = TEXT_DIM},
			)
		}
	}
	folder_quick_rules(ui)
	if nendo.box()({width = nendo.grow(), direction = .Column, gap = 4}) {
		folder_editor_link(.Rules, "\U000f056b", tr("Advanced rules"))
		folder_editor_link(.Appearance, ICON_BRUSH, tr("Appearance and sorting"))
	}
}

@(private = "file")
folder_editor_appearance :: proc(ui: ^Ui_State, width: f32) {
	rgb, custom, valid := folder_color_draft(ui)
	preview := custom && valid ? folder_rgb(rgb) : ACCENT
	columns :=
		tap_size() ? clamp(int((width - 46 + 8) / 52), 1, 8) : clamp(int((width - 40 + 8) / 50), 4, 8)
	color_columns := tap_size() ? min(6, columns) : 6
	nendo.text(tr("Description"), {font = FONT_TITLE, size = 13, color = TEXT_DIM})
	folder_editor_field(
		ui,
		"FolderDescriptionBox",
		tr("Optional"),
		"",
		&ui.folder_description,
		.FolderDescription,
	)
	nendo.text(tr("Sort chats by"), {font = FONT_TITLE, size = 13, color = TEXT_DIM})
	if nendo.box(nendo.id("FolderSortOptions"))(
	{width = nendo.grow(), direction = .Column, gap = 2},
	) {
		labels := [Folder_Sort]string {
			.Recent = N_("Most recent activity"),
			.Name   = N_("Name A to Z"),
			.Unread = N_("Unread first"),
		}
		corner := rr(14).top_left
		for mode in Folder_Sort {
			selected := mode == ui.folder_sort
			top := mode == .Recent ? corner : 0
			bottom := mode == .Unread ? corner : 0
			if nendo.box(nendo.id("FolderSort", u32(mode)))(
			{
				width = nendo.grow(),
				height = nendo.fit(min = settings_tap_size(44)),
				padding = {left = 16, right = 16, top = 8, bottom = 8},
				gap = 12,
				align = {y = .Center},
				color = selected ? SELECTED : hovered() ? HOVER : ROW_BG,
				radius = {top, top, bottom, bottom},
			},
			) {
				if nendo.box()({width = nendo.grow()}) {
					nendo.text(tr(labels[mode]), {font = FONT_BODY, size = 15, color = TEXT})
				}
				if selected {nendo.text(ICON_CHECK, {font = FONT_ICON, size = 18, color = ACCENT})}
				if hovered() {cursor_raise(.Pointer)}
			}
		}
	}
	eyebrow(tr("COLOR"))
	if nendo.box(nendo.id("FolderColorDefault"))(
	{
		height = nendo.fixed(tap_size() ? tap_min() : 32),
		padding = {left = 10, right = 10},
		gap = 8,
		align = {y = .Center},
		color = !custom ? SELECTED : (hovered() ? HOVER : ROW_BG),
		border = {color = !custom ? ACCENT : FIELD_BORDER, width = bw()},
		radius = rr(8),
	},
	) {
		nendo.text(ICON_FOLDER, {font = FONT_ICON, size = 13, color = ACCENT})
		nendo.text(tr("Default"), {font = FONT_TITLE, size = 13, color = TEXT})
		if hovered() {cursor_raise(.Pointer)}
	}
	for row in 0 ..< (len(FOLDER_COLORS) + color_columns - 1) / color_columns {
		if nendo.box(nendo.id("FolderColorRow", u32(row)))({width = nendo.grow(), gap = 8}) {
			for column in 0 ..< color_columns {
				i := row * color_columns + column
				if i >= len(FOLDER_COLORS) {break}
				selected := custom && valid && rgb == FOLDER_COLORS[i]
				if nendo.box(nendo.id("FolderColor", u32(i)))(
				{
					width = nendo.fixed(tap_size() ? tap_min() : 34),
					height = nendo.fixed(tap_size() ? tap_min() : 34),
					align = {x = .Center, y = .Center},
					color = selected ? SELECTED : (hovered() ? HOVER : ROW_BG),
					border = {color = selected ? ACCENT : FIELD_BORDER, width = bw()},
					radius = rr(8),
				},
				) {
					if nendo.box(nendo.id("FolderColorSwatch", u32(i)))(
					{
						width = nendo.fixed(20),
						height = nendo.fixed(20),
						color = folder_rgb(FOLDER_COLORS[i]),
						radius = rr(10),
					},
					) {}
					if hovered() {
						tooltip(tr(FOLDER_COLOR_NAMES[i]))
						cursor_raise(.Pointer)
					}
				}
			}
		}
	}
	nendo.text(tr("Custom color"), {font = FONT_TITLE, size = 13, color = TEXT_DIM})
	if nendo.box(nendo.id("FolderColorBox"))(
	{
		width = nendo.grow(),
		height = nendo.fixed(tap_size() ? tap_min() : 36),
		padding = {left = 12, right = 12},
		align = {y = .Center},
		color = ROW_BG,
		radius = rr(9),
		border = {color = ui.focus == .FolderColor ? ACCENT : FIELD_BORDER, width = bw()},
	},
	) {
		field_text(
			ui,
			"FolderColorBox",
			&ui.folder_color_input,
			"#RRGGBB",
			ui.focus == .FolderColor,
			13,
			TEXT_LO,
		)
	}
	eyebrow(tr("ICON"))
	if nendo.box(nendo.id("FolderIconGrid"))(
	{direction = .Column, width = nendo.grow(), gap = 8},
	) {
		for row in 0 ..< (len(FOLDER_ICONS) + columns - 1) / columns {
			if nendo.box(nendo.id("FolderIconRow", u32(row)))({width = nendo.grow(), gap = 8}) {
				for column in 0 ..< columns {
					i := row * columns + column
					if i >= len(FOLDER_ICONS) {
						if nendo.box(nendo.id("FolderIconGap", u32(i)))({width = nendo.grow()}) {}
						continue
					}
					selected := ui.folder_icon == i
					if nendo.box(nendo.id("FolderIcon", u32(i)))(
					{
						width = nendo.grow(),
						height = nendo.fixed(tap_size() ? tap_min() : 42),
						align = {x = .Center, y = .Center},
						color = selected ? SELECTED : (hovered() ? HOVER : ROW_BG),
						border = {color = selected ? ACCENT : FIELD_BORDER, width = bw()},
						radius = rr(9),
					},
					) {
						folder_icon_draw(i, 20, preview)
						if hovered() {
							tooltip(tr(FOLDER_ICON_NAMES[i]))
							cursor_raise(.Pointer)
						}
					}
				}
			}
		}
	}
}

@(private)
folder_settings_editor :: proc(ui: ^Ui_State, width: f32, viewport: f32 = 0) {
	scrolling := viewport > 0
	body := nendo.id("FolderEditorBody")
	if nendo.box(body)(
	{
		direction = .Column,
		width = nendo.grow(),
		height = nendo.fit(max = viewport),
		gap = ui.folder_edit_page == .Form ? 16 : 12,
		padding = {right = scrolling ? 8 : 0, bottom = 4},
		clip = {y = scrolling, scroll = scrolling},
	},
	) {
		switch ui.folder_edit_page {
		case .Form:
			folder_editor_form(ui)
		case .Chats:
			folder_include_picker(ui)
		case .Rules:
			folder_rules_editor(ui)
		case .Appearance:
			folder_editor_appearance(ui, width)
		}
	}
	if scrolling {scrollbar(body, 14)}
}

@(private)
folder_settings_can_save :: proc(ui: ^Ui_State) -> bool {
	return ui.folder_edit_page != .Form || strings.trim_space(string(ui.folder_input[:])) != ""
}

// A destination picker and a separate, compact folder editor share one shell.
folder_modal :: proc(ui: ^Ui_State) {
	inset :: 20
	gap :: 16
	moving := ui.folder_mode == .Move
	width := modal_w(nendo.id("FolderModal"), moving ? 440 : 480)
	height := modal_h(720)
	header_height := settings_tap_size(40)
	if nendo.box(nendo.id("FolderModal"))(
	{
		direction = .Column,
		width = nendo.fixed(width),
		height = nendo.fit(max = height),
		padding = nendo.pad(inset),
		gap = gap,
		floating = {
			attach_to = .Root,
			z = 13,
			offset = {0, rise(nendo.id("FolderModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
		color = CARD,
		clip = {y = moving, scroll = moving},
		radius = rr(16),
		border = {color = CARD_BORDER, width = bw()},
	},
	) {
		if nendo.box(nendo.id("FolderHead"))(
		{
			width = nendo.grow(),
			height = moving ? nendo.fit() : nendo.fixed(header_height),
			gap = 12,
			align = {y = .Center},
		},
		) {
			if nendo.box(nendo.id("FolderTitle"))({width = nendo.grow()}) {
				title := tr("Move to folder")
				if !moving {
					switch ui.folder_edit_page {
					case .Form:
						title = ui.folder_mode == .Edit ? tr("Edit folder") : tr("New folder")
					case .Chats:
						title = tr("Included chats")
					case .Rules:
						title = tr("Advanced rules")
					case .Appearance:
						title = tr("Appearance and sorting")
					}
				}
				nendo.text(title, {font = FONT_TITLE, size = 20, color = TEXT, wrap = .Words})
			}
			if nendo.box(nendo.id("FolderClose"))(
			{
				width = nendo.fit(min = tap_size() ? tap_min() : 0),
				height = nendo.fit(min = tap_size() ? tap_min() : 0),
				padding = nendo.pad(7),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(7),
				border = kb_focus == "FolderClose" ? kb_ring(ACCENT) : {},
			},
			) {
				icon := !moving && ui.folder_edit_page != .Form ? "\U000f004d" : ICON_CLOSE
				nendo.text(icon, {font = FONT_ICON, size = moving ? 12 : 16, color = TEXT_DIM})
				if hovered() {cursor_raise(.Pointer)}
			}
		}
		if moving {
			nendo.text(
				len(ui.prefs.folders) == 0 ? tr("You have no folders yet. Create one with New folder.") : tr("Choose a destination for this chat."),
				{font = FONT_BODY, size = 13, color = TEXT_DIM},
			)
			if folder_searchable(ui) {
				if nendo.box(nendo.id("FolderSearchBox"))(
				{
					width = nendo.grow(),
					height = nendo.fixed(tap_size() ? tap_min() : 40),
					padding = {left = 12, right = 12},
					gap = 10,
					align = {y = .Center},
					color = ROW_BG,
					radius = rr(9),
					border = {color = ui.focus == .Folder ? ACCENT : FIELD_BORDER, width = bw()},
				},
				) {
					nendo.text(ICON_SEARCH, {font = FONT_ICON, size = 13, color = TEXT_LO})
					field_text(
						ui,
						"FolderSearchBox",
						&ui.folder_search,
						tr("Search folders..."),
						ui.focus == .Folder,
						13,
						TEXT_LO,
					)
				}
			}
			query :=
				folder_searchable(ui) ? strings.to_lower(strings.trim_space(string(ui.folder_search[:])), context.temp_allocator) : ""
			current, placed := ui.prefs.folder_of[ui.folder_gid]
			following_rules := ui.folder_gid != "" && !placed
			destinations := make([]int, len(ui.prefs.folders), context.temp_allocator)
			matches := 0
			for name, i in ui.prefs.folders {
				if following_rules {
					includes := ui.prefs.folder_includes[name]
					excludes := ui.prefs.folder_excludes[name]
					following_rules = !includes[ui.folder_gid] && !excludes[ui.folder_gid]
				}
				if query != "" &&
				   !strings.contains(
						   strings.to_lower(folder_label(ui, name), context.temp_allocator),
						   query,
					   ) {continue}
				destinations[matches] = i
				matches += 1
			}
			if nendo.box(nendo.id("FolderList"))(
			{
				direction = .Column,
				width = nendo.grow(),
				height = nendo.fit(max = max(FOLDER_DESTINATION_H, min(264, modal_h(580) - 290))),
				clip = {y = true, scroll = true},
			},
			) {
				if matches > 0 {
					rows := nendo.virtual_rows(
						nendo.id("FolderDestinationRows"),
						matches,
						FOLDER_DESTINATION_H,
						gap = 4,
					)
					for i in destinations[rows.first:rows.end] {
						name := ui.prefs.folders[i]
						folder_destination(ui, name, i, ui.folder_gid != "" && name == current)
					}
				} else if query != "" {
					nendo.text(
						tr("No folders match your search."),
						{font = FONT_BODY, size = 13, color = TEXT_LO},
					)
				}
			}
			scrollbar(nendo.id("FolderList"), 14)
			// Keep Unfiled reachable even while searching or scrolling a long list.
			folder_destination(ui, "", len(ui.prefs.folders), following_rules)
		} else {
			actions_height := tap_size() ? tap_min() : 36
			viewport := max(1, height - 2 * (inset + gap) - header_height - actions_height)
			folder_settings_editor(ui, width - 2 * inset - 8, viewport)
		}
		if nendo.box(nendo.id("FolderActions"))({width = nendo.grow(), gap = 10}) {
			if moving {
				folder_action("FolderNew", tr("New folder"))
			}
			if nendo.box(nendo.id("FolderActionsGap"))({width = nendo.grow()}) {}
			if ui.folder_edit_page == .Form {folder_action("FolderCancel", tr("Cancel"))}
			if !moving {
				folder_action(
					"FolderSave",
					ui.folder_edit_page != .Form ? tr("Done") : (ui.folder_mode == .Edit ? tr("Save") : tr("Create folder")),
					true,
				)
			}
		}
	}
	if moving {scrollbar(nendo.id("FolderModal"), 14)}
}

// Open the row menu at the pointer, clamped like the message one
// (ponytail: rough clamp from an estimated panel size).
open_row_menu :: proc(ui: ^Ui_State, index: int) {
	ui.row_mute_menu = false
	m := rl.GetMousePosition()
	ui.row_menu = index
	ui.row_menu_x, ui.row_menu_y = panel_pos(m.x / UI_ZOOM, m.y / UI_ZOOM, 230, 320)
}

// Clicks in the open row menu; anything unhandled closes it.
handle_row_menu :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.row_menu < 0 || ui.row_menu >= len(ui.chats) || rl.IsKeyPressed(.ESCAPE) {
		ui.row_menu = -1
		return
	}
	if rl.IsMouseButtonPressed(.RIGHT) && !nendo.pointer_over(nendo.id("RowMenu")) {
		ui.row_menu = -1
		return
	}
	if !mouse_released() {
		return
	}
	if menu_keep(nendo.id("RowMenu")) {return}
	index := ui.row_menu
	gid := ui.chats[index].group_id
	ui.row_menu = -1

	if ui.row_mute_menu {
		now := notify_now_ms()
		deadline: i64
		switch {
		case nendo.pointer_over(nendo.id("MuteHour")): deadline = now + 3_600_000
		case nendo.pointer_over(nendo.id("MuteEightHours")): deadline = now + 8 * 3_600_000
		case nendo.pointer_over(nendo.id("MuteTomorrow")): deadline = chat_mute_tomorrow_ms(now)
		case nendo.pointer_over(nendo.id("MuteForever")):
		case: return
		}
		chat_notify_mode_choose(ui, client, ui.chats[index], .Nothing, deadline)
		return
	}

	if nendo.pointer_over(nendo.id("RowInfo")) {
		select_chat(ui, client, index)
		open_group_info(ui, client, .Settings)
		return
	}
	if nendo.pointer_over(nendo.id("RowFolder")) {
		open_folder_modal(ui, gid)
		return
	}
	if nendo.pointer_over(nendo.id("RowArchive")) {
		start_archive_job(ui, client, gid, .Archive_Chat)
		return
	}
	if nendo.pointer_over(nendo.id("RowPin")) {
		toggle_flag(&ui.prefs.pinned, gid)
		save_settings(ui)
		return
	}
	if nendo.pointer_over(nendo.id("RowMute")) {
		chat := ui.chats[index]
		if chat_notify_mode(ui, chat, notify_now_ms()) != .Nothing {
			ui.row_menu, ui.row_mute_menu = index, true
			return
		}
		mode := chat.native_muted && chat.has_muted_until ? chat_unmuted_mode(ui, chat) : .All
		chat_notify_mode_choose(ui, client, chat, mode == .Mentions ? .Mentions : .All)
		return
	}
	if nendo.pointer_over(nendo.id("RowRead")) {
		mark_chat_read(ui, client, index)
		return
	}
	if nendo.pointer_over(nendo.id("RowUnread")) {
		ui.prefs.unread_ids[strings.clone(gid)] = true
		save_settings(ui)
		return
	}
	if nendo.pointer_over(nendo.id("RowExportHtml")) {
		export_chat(ui, client, .Html, index)
		return
	}
	if nendo.pointer_over(nendo.id("RowDeleteLocal")) {
		ask_delete_local_copy(ui, ui.chats[index])
		return
	}
	if nendo.pointer_over(nendo.id("RowExportMd")) {
		export_chat(ui, client, .Markdown, index)
		return
	}
}

// Clear a chat's badge without opening it: drop the manual reminder
// and tell marmot the latest message was read.
mark_chat_read :: proc(ui: ^Ui_State, client: ^marmot.Client, index: int) {
	chat := ui.chats[index]
	if chat.group_id in ui.prefs.unread_ids {
		delete_key(&ui.prefs.unread_ids, chat.group_id)
		save_settings(ui)
	}
	if len(chat.last_id) == 0 {
		return
	}

	row: ^marmot.Chat_List_Row
	account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
	group := strings.clone_to_cstring(chat.group_id, context.temp_allocator)
	message := strings.clone_to_cstring(chat.last_id, context.temp_allocator)
	if marmot.mark_timeline_message_read(client, account, group, message, &row) != .OK {
		set_status(
			ui,
			fmt.aprintf(tr("Couldn't mark the chat read. %s"), marmot.last_error()),
			.Error,
		)
		return
	}
	if row == nil {return}
	chat_read_apply(ui, row, &ui.chats[index], explicit = true)
	marmot.chat_list_row_free(row)
}

@(private)
close_folder_modal :: proc(ui: ^Ui_State) {
	if ui.folder_inline {folder_editor_reset_scroll(ui)}
	folder_editor_reset_members(ui)
	ui.folder_open = false
	ui.focus = .Compose
	ui.ed_target = nil
	kb_focus = ""
	touch_field = {}
}

@(private = "file")
folder_editor_open_page :: proc(
	ui: ^Ui_State,
	page: Folder_Edit_Page,
	focus: Focus,
	anchor: string = "",
) {
	if ui.folder_edit_page == .Form && page != .Form {drop_empty_folder_keyword(ui)}
	ui.folder_edit_page = page
	ui.focus = focus
	ui.ed_target = nil
	kb_focus = ""
	touch_field = {}
	folder_editor_reset_scroll(ui, anchor)
}

@(private = "file")
folder_editor_keys :: proc(ui: ^Ui_State) -> Control_Key {
	if tab_step() == 0 {
		return(
			ui.focus == .Compose && kb_focus != "" && (rl.IsKeyPressed(.SPACE) || rl.IsKeyPressed(.ENTER)) ? .Pressed : .None \
		)
	}
	order: [FOLDER_RULES_CAP + 16]string
	order[0] = "FolderClose"
	n := 1
	can_save := folder_settings_can_save(ui)
	if ui.folder_inline && can_save {
		order[n] = "FolderSave"
		n += 1
	}
	first_rule := n
	rule_indices: [FOLDER_RULES_CAP]int
	rule_count := 0
	switch ui.folder_edit_page {
	case .Form:
		if ui.focus == .Folder {kb_focus = "FolderBox"}
		if ui.focus == .FolderRule {
			kb_focus = "FolderQuickKeyword"
			drop_empty_folder_keyword(ui)
		}
		n += copy(order[n:], []string{"FolderBox", FOLDER_EDIT_LINKS[.Chats]})
		n += folder_quick_keys(ui, order[n:])
		order[n], order[n + 1] = FOLDER_EDIT_LINKS[.Rules], FOLDER_EDIT_LINKS[.Appearance]
		n += 2
	case .Chats:
		order[n] = "FolderIncludeSearch"
		n += 1
		if _, failed := folder_preview_status(ui); failed {
			order[n] = "FolderIncludeRetry"
			n += 1
		}
		if ui.focus == .FolderIncludeSearch {kb_focus = "FolderIncludeSearch"}
	case .Rules:
		for draft, index in ui.folder_rules {
			if !folder_rule_typed(draft.kind) {continue}
			id := folder_rule_box_id(draft.field_id)
			if ui.focus == .FolderRule && ui.folder_rule_focus == index {kb_focus = id}
			order[n] = id
			n += 1
			rule_indices[rule_count] = index
			rule_count += 1
		}
		if len(ui.folder_rules) < FOLDER_RULES_CAP {
			order[n], order[n + 1] = "FolderRuleAdd", "FolderGroupAdd"
			n += 2
		}
	case .Appearance:
		order[n], order[n + 1] = "FolderDescriptionBox", "FolderColorBox"
		n += 2
		if ui.focus == .FolderDescription {kb_focus = "FolderDescriptionBox"}
		if ui.focus == .FolderColor {kb_focus = "FolderColorBox"}
	}
	if !ui.folder_inline {
		if ui.folder_edit_page == .Form {
			order[n] = "FolderCancel"
			n += 1
		}
		if can_save {
			order[n] = "FolderSave"
			n += 1
		}
	}
	control_keys(order[:n])
	ui.focus = .Compose
	touch_field = {}
	if kb_focus == "FolderQuickKeyword" {
		if focus_folder_quick_keyword(ui) {
			folder_editor_focus(ui, .FolderRule, "FolderQuickKeyword")
			return .Moved
		}
		control_keys(order[:n])
	}
	switch kb_focus {
	case "FolderBox":
		folder_editor_focus(ui, .Folder, kb_focus)
	case "FolderIncludeSearch":
		folder_editor_focus(ui, .FolderIncludeSearch, kb_focus)
	case "FolderDescriptionBox":
		folder_editor_focus(ui, .FolderDescription, kb_focus)
	case "FolderColorBox":
		folder_editor_focus(ui, .FolderColor, kb_focus)
	case "FolderClose", "FolderSave", "FolderCancel":
	case:
		for id, index in order[first_rule:first_rule + rule_count] {
			if kb_focus != id {continue}
			ui.folder_rule_focus = rule_indices[index]
			folder_editor_focus(ui, .FolderRule, id)
			kb_focus = ""
			return .Moved
		}
		id := folder_quick_key_id(kb_focus)
		if id.id == 0 {id = nendo.id(kb_focus)}
		scroll_into_view(folder_editor_scroll_id(ui), id)
	}
	return .Moved
}

@(private = "file")
folder_editor_action :: proc(id: string, key: Control_Key) -> bool {
	return clicked(id) || (key == .Pressed && kb_focus == id)
}

@(private = "file")
folder_editor_base_member :: proc(ui: ^Ui_State, chat: ^Chat_Row_Ui) -> bool {
	context.allocator = context.temp_allocator
	set, _, _ := folder_rules_parse(ui)
	return folder_member_with_facts(
		folder_editor_membership(ui, set),
		chat.group_id,
		ui.prefs.folder_of[chat.group_id],
		folder_chat_facts(ui, chat, folder_editor_lookup(ui, set)),
	)
}

@(private = "file")
handle_folder_include_picker :: proc(ui: ^Ui_State, key: Control_Key) {
	if ui.focus == .FolderIncludeSearch {edit_text(ui, &ui.folder_include_search)}
	if field_mouse(ui, &ui.folder_include_search, "FolderIncludeSearch", 14) {
		ui.focus = .FolderIncludeSearch
		return
	}
	if label, failed := folder_preview_status(ui); label != "" {
		if failed && folder_editor_action("FolderIncludeRetry", key) {
			members, facts := folder_draft_reads(ui)
			for reads in folder_read_sources(ui) {
				if reads == nil {continue}
				if members && reads.members_failed {reads.members_attempted = false}
				reads.facts_attempted -= reads.facts_failed & facts
			}
		}
		return
	}
	if !mouse_released() {return}
	for source, part in ([2][]Chat_Row_Ui{ui.chats[:], ui.archived[:]}) {
		for &chat in source {
			if !folder_available_chat(&chat, part == 1) {continue}
			selected := nendo.pointer_over(folder_include_row_id(chat.group_id, true))
			if !selected &&
			   !nendo.pointer_over(folder_include_row_id(chat.group_id, false)) {continue}
			if edit, exists := &ui.folder_include_changes[chat.group_id]; exists {
				if folder_editor_base_member(ui, &chat) == !selected {
					key, _ := delete_key(&ui.folder_include_changes, chat.group_id)
					delete(key)
				} else {
					edit^ = !selected
				}
			} else {
				ui.folder_include_changes[strings.clone(chat.group_id)] = !selected
			}
			return
		}
	}
}

@(private = "file")
handle_folder_appearance :: proc(ui: ^Ui_State) {
	#partial switch ui.focus {
	case .FolderDescription:
		edit_text(ui, &ui.folder_description)
	case .FolderColor:
		edit_text(ui, &ui.folder_color_input)
	}
	if field_mouse(ui, &ui.folder_description, "FolderDescriptionBox", 14) {
		ui.focus = .FolderDescription
		return
	}
	if field_mouse(ui, &ui.folder_color_input, "FolderColorBox", 13) {
		ui.focus = .FolderColor
		return
	}
	if !mouse_released() {return}
	if nendo.pointer_over(nendo.id("FolderColorDefault")) {
		ed_set(ui, &ui.folder_color_input, "")
		return
	}
	for mode in Folder_Sort {
		if nendo.pointer_over(nendo.id("FolderSort", u32(mode))) {
			ui.folder_sort = mode
			return
		}
	}
	for color, i in FOLDER_COLORS {
		if nendo.pointer_over(nendo.id("FolderColor", u32(i))) {
			ed_set(ui, &ui.folder_color_input, fmt.tprintf("#%06X", color))
			return
		}
	}
	for _, i in FOLDER_ICONS {
		if nendo.pointer_over(nendo.id("FolderIcon", u32(i))) {
			ui.folder_icon = i
			return
		}
	}
}

// The outer modal dispatcher consumes every click, including dismissal.
handle_folder_modal :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.folder_edit_page == .Rules && handle_folder_rule_menu(ui) {
		return
	}
	if !ui.folder_inline && mouse_released() && !nendo.pointer_over(nendo.id("FolderModal")) {
		close_folder_modal(ui)
		return
	}
	if mouse_pressed() ||
	   (rl.TouchActive() && mouse_released()) ||
	   rl.IsMouseButtonPressed(.MIDDLE) {
		kb_focus = ""
	}
	key := ui.folder_mode == .Move ? Control_Key.None : folder_editor_keys(ui)
	if key == .Moved {return}
	back := folder_editor_action("FolderClose", key)
	cancel := rl.IsKeyPressed(.ESCAPE) || folder_editor_action("FolderCancel", key)
	save := folder_editor_action("FolderSave", key)
	if ui.folder_edit_page != .Form && (back || cancel || save) {
		link := FOLDER_EDIT_LINKS[ui.folder_edit_page]
		folder_editor_open_page(ui, .Form, .Compose, link)
		kb_focus = link
		return
	}
	if back {
		close_folder_modal(ui)
		return
	}
	if cancel {
		if ui.folder_mode == .Create && ui.folder_gid != "" {
			folder_editor_reset_draft(ui)
			folder_rules_load(ui, "")
			ui.folder_mode = .Move
			folder_editor_open_page(ui, .Form, folder_searchable(ui) ? .Folder : .Compose)
		} else {
			close_folder_modal(ui)
		}
		return
	}

	if ui.folder_mode == .Move {
		if folder_searchable(ui) {
			edit_text(ui, &ui.folder_search)
			if field_mouse(ui, &ui.folder_search, "FolderSearchBox") {
				ui.focus = .Folder
				return
			}
		}
		if clicked("FolderNew") {
			ui.folder_mode = .Create
			folder_editor_open_page(ui, .Form, .Folder)
			return
		}
		if mouse_released() {
			for name, i in ui.prefs.folders {
				if nendo.pointer_over(nendo.id("FolderDestination", u32(i))) {
					assign_folder(ui, name)
					return
				}
			}
			if nendo.pointer_over(nendo.id("FolderDestination", u32(len(ui.prefs.folders)))) {
				assign_folder(ui, "")
			}
		}
		return
	}

	if ui.focus == .FolderRule && ui.folder_rule_focus < len(ui.folder_rules) {
		edit_text(ui, &ui.folder_rules[ui.folder_rule_focus].input)
	}
	switch ui.folder_edit_page {
	case .Chats:
		handle_folder_include_picker(ui, key)
		return
	case .Rules:
		handle_folder_rules(ui, key)
		return
	case .Appearance:
		handle_folder_appearance(ui)
		return
	case .Form:
		if ui.focus == .Folder {edit_text(ui, &ui.folder_input)}
	}
	if field_mouse(ui, &ui.folder_input, "FolderBox", 16) {
		drop_empty_folder_keyword(ui)
		ui.focus = .Folder
		return
	}
	if handle_folder_quick_rules(ui, key) {return}
	for page in Folder_Edit_Page {
		if page == .Form || !folder_editor_action(FOLDER_EDIT_LINKS[page], key) {continue}
		focus := Focus.Compose
		if page == .Chats {
			ed_set(ui, &ui.folder_include_search, "")
			focus = .FolderIncludeSearch
		} else if page == .Appearance {
			focus = .FolderDescription
		}
		folder_editor_open_page(ui, page, focus)
		if page == .Chats && !ui.folder_inline {load_archived(client, ui)}
		return
	}
	if save || (ui.focus == .Folder && rl.IsKeyPressed(.ENTER)) {
		name := strings.trim_space(string(ui.folder_input[:]))
		if name == "" {
			toast(ui, tr("Enter a folder name."))
			folder_editor_focus(ui, .Folder, "FolderBox")
			return
		}
		old := folder_editor_saved_name(ui)
		if ui.folder_mode == .Edit {
			if old == "" {return}
			if name == folder_label(ui, old) {name = old}
		}
		for folder, i in ui.prefs.folders {
			if folder == name && (ui.folder_mode != .Edit || i != ui.folder_rename) {
				toast(ui, tr("Folder names must be unique. Choose a different name."))
				folder_editor_focus(ui, .Folder, "FolderBox")
				return
			}
		}
		rgb, custom, valid := folder_color_draft(ui)
		if !valid {
			toast(ui, tr("Enter a color as #RRGGBB."))
			folder_editor_open_page(ui, .Appearance, .FolderColor, "FolderColorBox")
			return
		}
		rules, bad, why := folder_rules_parse(ui)
		if bad >= 0 {
			toast(ui, why)
			ui.folder_rule_focus = bad
			folder_editor_open_page(
				ui,
				.Rules,
				.FolderRule,
				folder_rule_box_id(ui.folder_rules[bad].field_id),
			)
			return
		}
		folder_index := ui.folder_rename
		if ui.folder_mode == .Edit {
			if old != name {
				renamed := strings.clone(name)
				if ui.chat_folder == old {ui.chat_folder = renamed}
				for gid, folder in ui.prefs.folder_of {
					if folder == old {
						folder_place(ui, gid, name)
					}
				}
				if kind, is_default := folder_default_kind(ui.prefs, old); is_default {
					delete(ui.prefs.folder_defaults[kind])
					ui.prefs.folder_defaults[kind] = strings.clone(name)
				}
				folder_rename_chat_sets(&ui.prefs.folder_includes, old, name)
				folder_rename_chat_sets(&ui.prefs.folder_excludes, old, name)
				folder_store_description(&ui.prefs, old, "")
				if collapsed, ok := ui.prefs.collapsed_folders[old]; ok {
					ui.prefs.collapsed_folders[strings.clone(name)] = collapsed
				}
				delete_key(&ui.prefs.collapsed_folders, old)
				delete_key(&ui.prefs.folder_icons, old)
				delete_key(&ui.prefs.folder_colors, old)
				delete_key(&ui.prefs.folder_sorts, old)
				folder_rules_drop(ui, old)
				ui.prefs.folders[ui.folder_rename] = renamed
			}
		} else {
			folder_index = len(ui.prefs.folders)
			append(&ui.prefs.folders, strings.clone(name))
		}
		if ui.folder_sort == .Recent {
			delete_key(&ui.prefs.folder_sorts, name)
		} else {
			ui.prefs.folder_sorts[ui.prefs.folders[folder_index]] = ui.folder_sort
		}
		ui.prefs.folder_icons[strings.clone(name)] = clamp(
			ui.folder_icon,
			0,
			len(FOLDER_ICONS) - 1,
		)
		if custom {
			ui.prefs.folder_colors[strings.clone(name)] = rgb
		} else {
			delete_key(&ui.prefs.folder_colors, name)
		}
		folder_rules_store(ui, name, rules)
		folder_store_description(
			&ui.prefs,
			name,
			strings.trim_space(string(ui.folder_description[:])),
		)
		for gid, included in ui.folder_include_changes {
			folder_set_member(&ui.prefs.folder_includes, name, gid, included)
			folder_set_member(&ui.prefs.folder_excludes, name, gid, !included)
		}
		if ui.folder_mode == .Create && ui.folder_gid != "" {
			assign_folder(ui, name)
			return
		}
		save_settings(ui)
		close_folder_modal(ui)
	}
}

@(private = "file")
folder_store_description :: proc(prefs: ^Prefs, name, value: string) {
	if current, found := &prefs.folder_descriptions[name]; found {
		if current^ == value {return}
		if value == "" {
			key, previous := delete_key(&prefs.folder_descriptions, name)
			delete(previous)
			delete(key)
		} else {
			delete(current^)
			current^ = strings.clone(value)
		}
	} else if value != "" {
		prefs.folder_descriptions[strings.clone(name)] = strings.clone(value)
	}
}

@(private = "file")
folder_set_member :: proc(sets: ^map[string]map[string]bool, name, gid: string, enabled: bool) {
	if name not_in sets^ {
		if !enabled {return}
		sets[strings.clone(name)] = nil
	}
	flags, _ := &sets[name]
	if enabled {
		if value, found := &flags[gid]; found {
			value^ = true
		} else {
			flags[strings.clone(gid)] = true
		}
	} else {
		key, _ := delete_key(flags, gid)
		delete(key)
		if len(flags^) == 0 {folder_drop_chat_set(sets, name)}
	}
}

@(private = "file")
folder_rename_chat_sets :: proc(sets: ^map[string]map[string]bool, old, name: string) {
	if old not_in sets^ {return}
	key, flags := delete_key(sets, old)
	delete(key)
	sets[strings.clone(name)] = flags
}

@(private = "file")
folder_drop_chat_set :: proc(sets: ^map[string]map[string]bool, name: string) {
	key, flags := delete_key(sets, name)
	for gid in flags {delete(gid)}
	delete(flags)
	delete(key)
}

// Remove only organization metadata; the chats themselves are untouched.
@(private)
delete_folder :: proc(ui: ^Ui_State, index: int) {
	name := ui.prefs.folders[index]
	if ui.chat_folder == name {ui.chat_folder = ""}
	orphans := make([dynamic]string, context.temp_allocator)
	for gid, folder in ui.prefs.folder_of {
		if folder == name {
			append(&orphans, gid)
		}
	}
	for gid in orphans {
		folder_unplace(ui, gid)
	}
	if kind, is_default := folder_default_kind(ui.prefs, name); is_default {
		delete(ui.prefs.folder_defaults[kind])
		ui.prefs.folder_defaults[kind] = ""
	}
	folder_store_description(&ui.prefs, name, "")
	folder_drop_chat_set(&ui.prefs.folder_includes, name)
	folder_drop_chat_set(&ui.prefs.folder_excludes, name)
	delete_key(&ui.prefs.collapsed_folders, name)
	delete_key(&ui.prefs.folder_icons, name)
	delete_key(&ui.prefs.folder_colors, name)
	delete_key(&ui.prefs.folder_sorts, name)
	folder_rules_drop(ui, name)
	ordered_remove(&ui.prefs.folders, index)
	if ui.folder_rename == index {
		ui.folder_rename = -1
		clear(&ui.folder_input)
		clear(&ui.folder_description)
		clear(&ui.folder_color_input)
	} else if ui.folder_rename > index {
		ui.folder_rename -= 1
	}
	save_settings(ui)
}

// Put the modal's inbox row in `name` ("" hands it back to folder rules).
@(private = "file")
assign_folder :: proc(ui: ^Ui_State, name: string) {
	if ui.folder_gid == "" {return}
	gid := ui.folder_gid
	if name == "" {
		folder_unplace(ui, gid)
		for folder in ui.prefs.folders {
			folder_set_member(&ui.prefs.folder_includes, folder, gid, false)
			folder_set_member(&ui.prefs.folder_excludes, folder, gid, false)
		}
	} else {
		folder_set_member(&ui.prefs.folder_excludes, name, gid, false)
		folder_place(ui, gid, name)
	}
	save_settings(ui)
	close_folder_modal(ui)
}
