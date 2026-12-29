// Settings Control Panel and compact, immediately applied property pages.
package main

import "core:encoding/base64"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/windows"
import sdl "vendor:sdl3"

_ :: base64
_ :: windows
_ :: sdl

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

Settings_Section :: enum {
	Home,
	Appearance,
	Notifications,
	Chats,
	Language,
	Account,
	Privacy,
	Connection,
	Advanced,
	Help,
	Composer,
	Devices,
	Agents,
	Debug,
	KP,
	Mute,
	Folders,
}

SETTINGS_SECTIONS := [Settings_Section]string {
	.Home          = N_("Settings"),
	.Appearance    = N_("Appearance"),
	.Notifications = N_("Notifications"),
	.Chats         = N_("Chats"),
	.Language      = N_("Language & speech"),
	.Account       = N_("Account & devices"),
	.Privacy       = N_("Privacy & storage"),
	.Connection    = N_("Connection"),
	.Advanced      = N_("Advanced"),
	.Help          = N_("Help & about"),
	.Composer      = N_("Customize composer"),
	.Devices       = N_("Devices"),
	.Agents        = N_("AI agents"),
	.Debug         = N_("Debug"),
	.KP            = N_("KP inspector"),
	.Mute          = N_("Mute a conversation"),
	.Folders       = N_("Folders"),
}

DATE_FORMATS := []string{"Jun 12", "12 Jun", "2026-06-12"}
LOCALES := [][2]string {
	{"en", "English"},
	{"it", "Italiano"},
	{"de", "Deutsch"},
	{"ja", "日本語"},
	{"ko", "한국어"},
	{"fi", "Suomi"},
}

// ── Widgets ─────────────────────────────────────────────────────────

// Full-width settings row plate.
srow :: proc() -> nendo.Box {
	return {
		width = nendo.grow(),
		padding = nendo.pad(12),
		gap = 10,
		align = {y = .Center},
		color = ROW_BG,
		radius = rr(8),
	}
}

// Deliberately separate from srow: profile and other surfaces retain their cards.
settings_row :: proc(stacked: bool = false) -> nendo.Box {
	stacked := (stacked && (g_ui == nil || settings_body_width(g_ui) < 580)) || single_pane()
	return {
		width = nendo.grow(),
		direction = stacked ? .Column : .Row,
		padding = {top = 4, bottom = 4},
		gap = 12,
		align = {y = .Center},
	}
}

@(private = "file")
SETTINGS_CONTENT_MAX :: f32(740)

@(private)
SETTINGS_FOLDERS_INSET :: u16(16)

@(private = "file")
SETTINGS_FOLDER_MAX :: f32(560)

settings_body_width :: proc(ui: ^Ui_State) -> f32 {
	available := max(120, settings_main_w(ui) - (settings_main_w(ui) < 560 ? 32 : 56))
	return ui.settings_gallery ? available : min(available, SETTINGS_CONTENT_MAX)
}

// A row of choices. On phones it fills the width and scrolls sideways when
// translated labels outgrow it, instead of stacking into a column. `id` is
// the row's own element id: it is not open yet, so it cannot be looked up.
@(private)
settings_choices :: proc(id: nendo.Id) -> nendo.Box {
	if data := nendo.scroll(id);
	   single_pane() && data.found && data.content.width > data.viewport.width {
		append(&drag_targets, id)
	}
	return {
		width = single_pane() ? nendo.grow() : nendo.fit(),
		gap = 6,
		align = {y = .Center},
		clip = {x = single_pane(), scroll = single_pane()},
	}
}

@(private)
settings_tap_size :: proc(pointer_size: f32) -> f32 {
	return tap_size() ? max(tap_min(), pointer_size) : pointer_size
}

@(private)
SETTINGS_PANE_W :: 192

@(private)
settings_wide :: proc() -> bool {
	return !single_pane() && f32(rl.GetScreenWidth()) / UI_ZOOM >= 600
}

@(private)
settings_main_w :: proc(ui: ^Ui_State) -> f32 {
	w := settings_modal(ui) ? SETTINGS_MODAL_W : f32(rl.GetScreenWidth()) / UI_ZOOM
	return w - (settings_wide() ? SETTINGS_PANE_W : 0)
}

@(private)
settings_float_z :: proc(ui: ^Ui_State, inline_z: i16 = 5) -> i16 {
	return settings_modal(ui) ? SETTINGS_MODAL_Z : inline_z
}

@(private)
settings_box :: proc() -> nendo.Box {
	return {
		width = nendo.grow(),
		direction = .Column,
		gap = 4,
		padding = nendo.pad(10),
		color = PLATE,
		radius = rr(9),
		border = {color = FIELD_BORDER, width = bw()},
	}
}

@(private)
settings_line :: proc() -> nendo.Box {
	return {
		width = nendo.grow(),
		height = nendo.fit(min = settings_tap_size(30)),
		padding = {top = 4, bottom = 4},
		gap = 10,
		align = {y = .Center},
	}
}

@(private)
settings_divider :: proc() {
	if nendo.box()({width = nendo.grow(), height = nendo.fixed(1), color = DIVIDER}) {}
}

settings_group :: proc(label: string) {
	nendo.text(label, {font = FONT_TITLE, size = 16, color = TEXT})
}

// Enabled controls in layout order, shared by keyboard and pointer input.
@(private)
settings_check_ids: [48]string
@(private)
settings_check_count: int

@(private)
settings_register :: proc(id: string) {
	if settings_check_count == len(settings_check_ids) {return}
	settings_check_ids[settings_check_count] = id
	settings_check_count += 1
}

@(private)
Settings_Control_State :: enum {
	Enabled,
	Disabled,
}

@(private)
settings_check :: proc(
	id_str: string,
	checked: bool,
	title: string,
	sub: string,
	state: Settings_Control_State = .Enabled,
) {
	enabled := state == .Enabled
	if enabled {settings_register(id_str)}
	row := settings_line()
	row.color = enabled && nendo.pointer_over(nendo.id(id_str)) ? HOVER : {}
	row.border = enabled && kb_focus == id_str ? kb_ring(ACCENT) : {}
	row.radius = rr(5)
	if nendo.box(nendo.id(id_str))(row) {
		row_labels(title, sub, enabled ? TEXT : TEXT_LO, enabled ? TEXT_DIM : TEXT_LO)
		toggle(nendo.id_local("Switch"), checked, state)
	}
}

@(private)
settings_radio_mark :: proc(selected: bool) {
	if nendo.box(nendo.id_local("Radio"))(
	{
		width = nendo.fixed(14),
		height = nendo.fixed(14),
		align = {x = .Center, y = .Center},
		color = CARD,
		border = {color = FIELD_BORDER, width = {1, 1, 1, 1, 0}},
		radius = nendo.radius(7),
	},
	) {
		if selected do if nendo.box(nendo.id_local("Selected"))({width = nendo.fixed(6), height = nendo.fixed(6), color = ACCENT, radius = nendo.radius(3)}) {}
	}
}

@(private)
settings_option :: proc(id_str: string, index: u32, label: string, selected: bool) {
	if nendo.box(nendo.id(id_str, index))(
	{
		height = nendo.fit(min = settings_tap_size(30)),
		padding = {left = 10, right = 10, top = 7, bottom = 7},
		gap = 6,
		align = {y = .Center},
		color = selected ? SELECTED : (hovered() ? HOVER : CARD),
		border = kb_focus == fmt.tprintf("%s%d", id_str, index) ? kb_ring(ACCENT) : nendo.Border{color = selected ? ACCENT : FIELD_BORDER, width = {1, 1, 1, 1, 0}},
		radius = rr(6),
	},
	) {
		ink := TEXT
		if MESSAGE_SURFACE_TEXT {
			fill := selected ? SELECTED : hovered() ? HOVER : CARD
			ink = readable_ink(
				CARD_TEXT,
				mix_color(PANEL, fill, fill.a / 255),
				high_contrast_enabled(g_prefs) ? 7 : 4.5,
			)
		}
		nendo.text(label, {font = FONT_BODY, size = 12, color = ink})
	}
}

@(private)
settings_button :: proc(
	id_str: string,
	label: string,
	color: nendo.Color = {},
	state: Settings_Control_State = .Enabled,
) {
	enabled := state == .Enabled
	down := enabled ? press_down(nendo.id(id_str)) : 0
	if nendo.box(nendo.id(id_str))(
	{
		width = nendo.fit(min = 56),
		height = nendo.fixed(settings_tap_size(30)),
		padding = {left = 12, right = 12, top = down},
		align = {x = .Center, y = .Center},
		color = enabled && hovered() ? HOVER : CARD,
		border = enabled && kb_focus == id_str ? kb_ring(ACCENT) : nendo.Border{color = enabled && color.a != 0 ? color : FIELD_BORDER, width = {1, 1, 1, 1, 0}},
		radius = rr(7),
	},
	) {
		nendo.text(
			label,
			{
				font = FONT_BODY,
				size = 12,
				color = !enabled ? TEXT_LO : (color.a != 0 ? color : TEXT),
			},
		)
	}
}

@(private)
settings_row_icon :: proc(id: nendo.Id, icon, label: string, hover_ink: nendo.Color = TEXT_DIM) {
	size := settings_tap_size(30)
	if nendo.box(id)(
	{
		width = nendo.fixed(size),
		height = nendo.fixed(size),
		align = {x = .Center, y = .Center},
		color = hovered() ? HOVER : {},
		radius = rr(6),
	},
	) {
		if hovered() {
			tooltip(label)
			cursor_raise(.Pointer)
		}
		nendo.text(icon, {font = FONT_ICON, size = 13, color = hovered() ? hover_ink : TEXT_DIM})
	}
}

@(private)
settings_nav_button :: proc(id, label: string, state: Settings_Control_State = .Enabled) {
	if state == .Enabled {settings_register(id)}
	settings_button(id, label, state = state)
}

@(private)
settings_nav_row :: proc(id, title, detail: string) {
	settings_register(id)
	row := settings_line()
	row.color = nendo.pointer_over(nendo.id(id)) ? HOVER : {}
	row.border = kb_focus == id ? kb_ring(ACCENT) : {}
	row.radius = rr(5)
	if nendo.box(nendo.id(id))(row) {
		row_labels(title, detail)
		nendo.text("›", {font = FONT_TITLE, size = 18, color = TEXT_DIM})
	}
}

@(private)
row_labels :: proc(
	title, sub: string,
	title_color: nendo.Color = {},
	sub_color: nendo.Color = {},
) {
	color := title_color
	if color.a == 0 {
		color = TEXT
	}
	if nendo.box(nendo.id_local("RowLabels"))(
	{width = nendo.grow(), direction = .Column, gap = 3},
	) {
		nendo.text(title, {font = FONT_TITLE, size = 13, color = color})
		if len(sub) > 0 {
			nendo.text(
				sub,
				{font = FONT_BODY, size = 11, color = sub_color.a == 0 ? TEXT_DIM : sub_color},
			)
		}
	}
}

// On/off pill.
toggle :: proc(id: nendo.Id, on: bool, state: Settings_Control_State = .Enabled) {
	enabled := state == .Enabled
	if nendo.box(id)(
	{
		width = nendo.fixed(34),
		height = nendo.fixed(18),
		padding = nendo.pad(2),
		align = {x = on ? .Right : .Left, y = .Center},
		color = on && enabled ? ACCENT : ROW_BG,
		radius = rr(9),
		border = on && enabled ? {} : nendo.Border{color = FIELD_BORDER, width = bw()},
	},
	) {
		if nendo.box(nendo.id_local("Knob"))(
		{
			width = nendo.fixed(14),
			height = nendo.fixed(14),
			color = !enabled ? TEXT_LO : on ? ON_ACCENT : TEXT_DIM,
			radius = rr(7),
		},
		) {}
	}
}

@(private)
settings_heading :: proc(ui: ^Ui_State, wide: bool) {
	inline := wide || (settings_main_w(ui) >= 270 && f32(rl.GetScreenHeight()) / UI_ZOOM < 300)
	if nendo.box(nendo.id("SettingsHead"))(
	{
		width = nendo.grow(),
		direction = inline ? .Row : .Column,
		align = {y = .Center},
		padding = {left = 16, right = 16, top = 8, bottom = 5},
		gap = 8,
	},
	) {
		parent := settings_category(ui.settings_section)
		back_to_results := ui.settings_search_return == ui.settings_section
		if !wide || ui.settings_gallery || parent != ui.settings_section {
			label := tr("All settings")
			switch {
			case ui.composer_settings_from_chat:
				label = tr("Back to chat")
			case ui.settings_gallery:
				label = tr("Appearance")
			case ui.settings_section == .Agents && ui.agent_connector > 0:
				label = tr("AI agents")
			case back_to_results:
				label = tr("Search results")
			case parent != ui.settings_section:
				label = tr(SETTINGS_SECTIONS[parent])
			}
			caption := fmt.tprintf("‹ %s", label)
			settings_button("SettingsBack", caption)
			settings_register_nav(ui, "SettingsBack")
		}
		title :=
			ui.settings_gallery ? tr("Browse themes") : tr(SETTINGS_SECTIONS[ui.settings_section])
		if nendo.box(nendo.id_local("Title"))({width = nendo.grow()}) {
			nendo.text(title, {font = FONT_TITLE, size = 21, color = TEXT})
		}
	}
}

settings_pane :: proc(ui: ^Ui_State) {
	if !settings_available(ui, ui.settings_section) {
		settings_open(ui, nil, settings_category(ui.settings_section))
	}
	wide := settings_wide()
	query := settings_query(ui)
	index := settings_index(ui)
	folders := !index && ui.settings_section == .Folders
	folder_editor := folders && ui.folder_open && ui.folder_inline
	floating := settings_modal(ui)
	card: nendo.Box = {
		width  = nendo.grow(),
		height = nendo.grow(),
	}
	if floating {
		card.width = nendo.fixed(SETTINGS_MODAL_W)
		card.height = nendo.fixed(modal_h(600))
		card.floating = {
			attach_to = .Root,
			z = SETTINGS_MODAL_Z,
			attach = {element = .Center_Center, parent = .Center_Center},
		}
		card.border = {
			color = ELEVATED_BORDER,
			width = bw(),
		}
		card.color = PANEL
		card.radius = rr(14)
	}
	if ui.settings_section == .Appearance {clear(&theme_control_order)}
	if nendo.box(nendo.id("SettingsRoot"))(card) {
		if wide {
			if nendo.box(nendo.id("SettingsSidebar"))(
			{
				width = nendo.fixed(SETTINGS_PANE_W),
				height = nendo.grow(),
				direction = .Column,
				padding = nendo.pad(10),
				gap = 9,
				color = floating ? {} : STATUS_BAR,
				border = {color = DIVIDER, width = {right = 1}},
			},
			) {
				settings_nav_box(ui)
				if nendo.box(nendo.id("SettingsTaskPane"))(
				{
					width = nendo.grow(),
					height = nendo.grow(),
					direction = .Column,
					gap = 8,
					clip = {y = true, scroll = true},
				},
				) {
					if query != "" {settings_result_list(ui)} else {settings_categories(ui)}
				}
				scrollbar(nendo.id("SettingsTaskPane"), settings_float_z(ui))
			}
		}
		if nendo.box(nendo.id("SettingsMain"))(
		{
			width = nendo.grow(),
			height = nendo.grow(),
			direction = .Column,
			align = {x = folders ? .Center : .Left},
			color = folders ? CARD_WELL : (floating ? {} : PANEL),
		},
		) {
			// Keep folder export feedback above the backdrop and outside the scrolling page.
			if floating {
				if ui.transcript != nil && ui.transcript.folder != nil {export_progress(ui)}
				if ui.banner != "" && ui.banner == ui.folder_export_error {
					if nendo.box(nendo.id("FolderExportError"))({width = nendo.grow(), padding = nendo.pad(12)}) {
						nendo.text(ui.banner, {font = FONT_BODY, size = 13, color = DANGER})
					}
				}
			}
			side := settings_main_w(ui) < 560 ? u16(12) : u16(24)
			page_inset := nendo.Padding {
				left   = side,
				right  = side + 8,
				top    = side,
				bottom = side,
			}
			if folders {
				page_inset = nendo.pad(SETTINGS_FOLDERS_INSET)
				settings_folders_heading(ui, folder_editor)
			} else if !index {
				settings_heading(ui, wide)
			} else if !wide {
				if nendo.box(nendo.id("SettingsCompactSearch"))(
				{
					width = nendo.grow(),
					direction = .Column,
					gap = 7,
					padding = {left = side, right = side + 8, top = 6},
				},
				) {
					settings_nav_box(ui)
				}
			}
			if nendo.box(nendo.id("SettingsPage"))(
			{
				width = nendo.grow(),
				height = nendo.grow(),
				direction = .Column,
				padding = page_inset,
				align = {x = folders ? .Center : .Left},
				clip = {y = true, scroll = true},
			},
			) {
				if nendo.box(nendo.id("SettingsContent"))(
				{
					width = nendo.percent(
						1,
						max = folders ? SETTINGS_FOLDER_MAX : ui.settings_gallery ? 0 : SETTINGS_CONTENT_MAX,
					),
					direction = .Column,
					gap = 12,
				},
				) {
					if index {
						if !wide {
							if query !=
							   "" {settings_result_list(ui)} else {settings_categories(ui)}
						} else {
							nendo.text(
								tr("Choose what you'd like to change."),
								{font = FONT_BODY, size = 14, color = TEXT_DIM},
							)
						}
					} else if nendo.box(nendo.id("SettingsSheet"))(
					{width = nendo.grow(), direction = .Column, gap = folders ? 8 : 12},
					) {
						#partial switch ui.settings_section {
						case .Appearance:
							settings_appearance(ui)
						case .Notifications:
							settings_notifications(ui)
						case .Chats:
							settings_chats(ui)
						case .Folders:
							width := min(
								settings_main_w(ui) - 2 * f32(SETTINGS_FOLDERS_INSET),
								SETTINGS_FOLDER_MAX,
							)
							if folder_editor {
								folder_settings_editor(ui, width)
							} else {
								settings_folders(ui, width)
							}
						case .Language:
							settings_language(ui)
						case .Account:
							settings_account(ui)
						case .Privacy:
							settings_storage(ui)
						case .Connection:
							settings_network(ui)
						case .Advanced:
							settings_advanced(ui)
						case .Help:
							settings_help(ui)
						case .Composer:
							settings_composer(ui)
						case .Devices:
							devices_pane(ui)
						case .Agents:
							settings_agents(ui)
						case .Debug:
							settings_debug(ui)
						case .KP:
							settings_kp(ui)
						case .Mute:
							settings_mute()
						}
					}
				}
				if !index && !folder_editor {settings_link_flash(ui)}
			}
			scrollbar(nendo.id("SettingsPage"), settings_float_z(ui))
		}
	}
	if open_now(nendo.id("ThemeEdit"), ui.theme_edit) {
		theme_edit_modal(ui)
	}
	// The destination picker is shared with message forwarding, which
	// mounts it in the chat pane; a theme share is raised from here.
	if open_now(nendo.id("FwdModal"), ui.fwd_open && ui.fwd_kind == .Theme) {
		forward_modal(ui)
	}
	if open_now(nendo.id("LangModal"), ui.lang_open) {
		lang_modal(ui)
	}
	if open_now(nendo.id("ShortModal"), ui.shortcuts_open) {
		shortcuts_modal(ui)
	}
	if open_now(nendo.id("BackupModal"), ui.backup_mode != .None) {
		backup_modal(ui)
	}
	if open_now(nendo.id("VaultPwModal"), ui.vault_pw_open) {
		vault_pw_modal(ui)
	}
}

@(private = "file")
settings_folders_heading :: proc(ui: ^Ui_State, editing: bool) {
	show_back := editing || !settings_wide()
	if nendo.box(nendo.id("SettingsHead"))(
	{
		width = nendo.percent(1, max = SETTINGS_FOLDER_MAX + 2 * f32(SETTINGS_FOLDERS_INSET)),
		height = nendo.fixed(64),
		padding = {left = show_back ? 4 : SETTINGS_FOLDERS_INSET, right = SETTINGS_FOLDERS_INSET},
		gap = 4,
		align = {y = .Center},
	},
	) {
		if show_back {
			back := editing ? "FolderClose" : "SettingsBack"
			if !editing {settings_register_nav(ui, back)}
			settings_folders_header_action(back, tr("Back"), "\U000f004d")
		}
		if nendo.box(nendo.id_local("Title"))({width = nendo.grow(), clip = {x = true}}) {
			title := tr("Folders")
			if editing {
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
			nendo.text(title, {font = FONT_TITLE, size = 22, color = TEXT, wrap = .Words})
		}
		if editing {
			settings_folders_header_action(
				"FolderSave",
				ui.folder_edit_page != .Form ? tr("Done") : ui.folder_mode == .Edit ? tr("Save") : tr("Create"),
				"",
				folder_settings_can_save(ui),
			)
		} else {
			settings_register("SettingsFolderNew")
			settings_folders_header_action("SettingsFolderNew", tr("New Folder"), "\U000f0415")
		}
	}
}

@(private = "file")
settings_folders_header_action :: proc(id, label, icon: string, enabled: bool = true) {
	if nendo.box(nendo.id(id))(
	{
		width = icon == "" ? nendo.fit(min = 48) : nendo.fixed(48),
		height = nendo.fixed(48),
		padding = icon == "" ? nendo.Padding{left = 16, right = 16} : {},
		align = {x = .Center, y = .Center},
		color = icon == "" ? (enabled ? ACCENT : ROW_BG) : enabled && hovered() ? HOVER : {},
		border = enabled && kb_focus == id ? kb_ring(ACCENT) : {},
		radius = rr(24),
	},
	) {
		if icon != "" {
			nendo.text(icon, {font = FONT_ICON, size = 24, color = TEXT})
			if hovered() {tooltip(label)}
		} else {
			nendo.text(
				label,
				{font = FONT_TITLE, size = 14, color = enabled ? ON_ACCENT : TEXT_LO},
			)
		}
		if enabled && hovered() {cursor_raise(.Pointer)}
	}
}

@(private)
settings_folders :: proc(ui: ^Ui_State, width: f32) {
	if nendo.box(nendo.id("SettingsFolderActions"))({width = nendo.grow(), direction = .Column}) {
		if len(ui.prefs.folders) == 0 {
			if nendo.box(nendo.id("FolderBoard"))(
			{
				width = nendo.grow(),
				height = nendo.fixed(140),
				direction = .Column,
				gap = 8,
				padding = nendo.pad(16),
				align = {x = .Center, y = .Center},
			},
			) {
				nendo.text(
					tr("No folders yet"),
					{font = FONT_TITLE, size = 22, color = TEXT, align = .Center},
				)
				nendo.text(
					tr("Create a folder to organize your chats."),
					{font = FONT_BODY, size = 14, color = TEXT_DIM, align = .Center},
				)
			}
		} else {
			folder_board(ui, width)
		}
	}

	enabled := folder_defaults_missing(ui.prefs)
	if enabled {settings_register("SettingsFolderRestore")}
	if nendo.box(nendo.id("SettingsFolderRestore"))(
	{
		width = nendo.grow(),
		height = nendo.fixed(56),
		padding = {left = 16, right = 16},
		gap = 12,
		align = {y = .Center},
		color = enabled && hovered() ? HOVER : ROW_BG,
		border = enabled && kb_focus == "SettingsFolderRestore" ? kb_ring(ACCENT) : {},
		radius = rr(16),
	},
	) {
		if nendo.box()({width = nendo.fixed(24), align = {x = .Center, y = .Center}}) {
			nendo.text(
				"\uf1da",
				{font = FONT_ICON, size = 20, color = enabled ? TEXT_DIM : TEXT_LO},
			)
		}
		nendo.text(
			tr("Restore default folders"),
			{font = FONT_BODY, size = 16, color = enabled ? TEXT : TEXT_LO},
		)
		if enabled && hovered() {cursor_raise(.Pointer)}
	}
	if nendo.box()({width = nendo.grow(), padding = {left = 16, right = 16}}) {
		nendo.text(
			tr("Restores missing Chats, Unread, and Groups folders. Your edits stay."),
			{font = FONT_BODY, size = 12, line_height = 16, color = TEXT_DIM},
		)
	}
}

@(private)
settings_tts_download :: proc(ui: ^Ui_State) {
	ready := true
	size: i64
	for bytes, i in TTS_MODEL_SIZES {
		size += bytes
		ready = ready && ui.tts.ready[i]
	}
	active :=
		ui.tts.file != nil &&
		(ui.tts.download_only || ui.tts.status == 'D' || (!ready && ui.tts.status == 'W'))
	failed := ui.tts.status == 'F' || ui.tts.status == 'E'
	label := ready ? tr("Downloaded") : tr("Not downloaded")
	fraction: f32
	if active && ui.tts.status == 'D' {
		bytes := f32(TTS_MODEL_SIZES[ui.tts.model]) * f32(ui.tts.percent) / 100
		for i in 0 ..< int(ui.tts.model) {
			bytes += f32(TTS_MODEL_SIZES[i])
		}
		fraction = bytes / f32(size)
		label = fmt.tprintf(tr("Downloading: %d%%"), int(fraction * 100))
		if ui.tts.percent == 100 {
			label = tr("Verifying download...")
		}
	} else if active {
		label = tr("Preparing download...")
	} else if ui.tts.status == 'E' {
		label = tr("Couldn't start the speech model download. Please try again.")
	} else if failed {
		label = tr("Couldn't download speech files. Please try again.")
	}
	if nendo.box(nendo.id_local("DownloadStatus"))(
	{width = nendo.grow(), direction = .Column, gap = 5},
	) {
		nendo.text(
			fmt.tprintf("%s · %.1f MB", label, f64(size) / 1_000_000),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
		if active && ui.tts.status == 'D' {
			if nendo.box(nendo.id_local("DownloadTrack"))(
			{width = nendo.grow(), height = nendo.fixed(4), color = PLATE, radius = rr(2)},
			) {
				if fraction > 0 {
					if nendo.box(nendo.id_local("DownloadFill"))(
					{
						width = nendo.percent(fraction),
						height = nendo.grow(),
						color = ACCENT,
						radius = rr(2),
					},
					) {}
				}
			}
		} else if active {
			busy_bar("TtsDownloadBusy")
		} else if ui.tts.file == nil && (!ready || failed) {
			settings_register("TtsDownload")
			settings_button(
				"TtsDownload",
				failed ? tr("Retry download") : tr("Download model"),
				ACCENT,
			)
		}
		if active && ui.tts.download_only {
			settings_register("TtsCancelDownload")
			settings_button("TtsCancelDownload", tr("Cancel download"))
		}
		if ui.tts.pending.text != "" {
			nendo.text(
				tr("Speech will play after the download."),
				{font = FONT_BODY, size = 11, color = TEXT_DIM},
			)
		}
	}
}

@(private)
settings_startup :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("StartupGroup"))(settings_box()) {
		settings_group(tr("Startup"))
		when ODIN_OS != .OpenBSD && ODIN_PLATFORM_SUBTARGET != .Android {
			if nendo.box(nendo.id("RowLaunch"))(settings_row()) {
				settings_check("TgLaunch", ui.prefs.launch_at_login, tr("Launch at login"), "")
			}
			settings_divider()
		}
		if ODIN_PLATFORM_SUBTARGET != .Android && !tap_size() {
			if nendo.box(nendo.id("RowTray"))(settings_row()) {
				settings_check(
					"TgTray",
					ui.prefs.start_in_tray,
					tr("Start minimized to tray"),
					tr("Takes effect on the next launch."),
				)
			}
			settings_divider()
			if nendo.box(nendo.id("RowMinTray"))(settings_row()) {
				settings_check(
					"TgMinTray",
					ui.prefs.minimize_tray,
					tr("Close to tray"),
					tr(
						"Closing the window hides it. The tray icon shows your unread total and brings it back.",
					),
				)
			}
			settings_divider()
		}
		if nendo.box(nendo.id("RowRestore"))(settings_row()) {
			settings_check(
				"TgRestore",
				ui.prefs.restore_last_chat,
				tr("Restore last selected chat on launch"),
				"",
			)
		}
	}
}

@(private)
settings_language :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("LanguageGroup"))(settings_box()) {
		settings_group(tr("Language and formats"))
		column := settings_row()
		column.direction = .Column
		column.gap = 8
		if nendo.box(nendo.id("RowLang"))(settings_line()) {
			row_labels(tr("Interface language"), "")
			settings_register("LangChange")
			if nendo.box(nendo.id("LangChange"))(
			{
				height = nendo.fixed(settings_tap_size(30)),
				padding = {left = 12, right = 12},
				gap = 10,
				align = {y = .Center},
				color = hovered() ? HOVER : CARD,
				border = kb_focus == "LangChange" ? kb_ring(ACCENT) : nendo.Border{color = FIELD_BORDER, width = bw()},
				radius = rr(7),
			},
			) {
				nendo.text(
					locale_label(ui.prefs.locale),
					{font = FONT_BODY, size = 12, color = TEXT},
				)
				nendo.text(ICON_DOWN, {font = FONT_ICON, size = 12, color = TEXT_DIM})
			}
		}
		settings_divider()
		if nendo.box(nendo.id("RowTimeFmt"))(column) {
			row_labels(tr("Time format"), "")
			if nendo.box(nendo.id("TimeFmtCol"))(settings_choices(nendo.id("TimeFmtCol"))) {
				settings_option("TimeFmt", 0, "14:30", !ui.prefs.hour12)
				settings_option("TimeFmt", 1, "2:30 PM", ui.prefs.hour12)
			}
		}
		settings_divider()
		if nendo.box(nendo.id("RowDateFmt"))(column) {
			row_labels(tr("Date format"), "")
			if nendo.box(nendo.id("DateFmtCol"))(settings_choices(nendo.id("DateFmtCol"))) {
				for label, i in DATE_FORMATS {
					settings_option("DateFmt", u32(i), label, ui.prefs.date_format == i)
				}
			}
		}
	}
	settings_translation(ui)
	settings_speech(ui)
}

@(private)
settings_chats :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("RowComposer"))(settings_box()) {
		settings_group(tr("Composer"))
		settings_check(
			"TgEnterNewline",
			ui.prefs.enter_inserts_newline,
			tr("Use Enter for new lines"),
			fmt.tprintf(
				tr("When on, use %s to send messages or save edits."),
				tr(composer_submit_chord()),
			),
		)
		settings_divider()
		settings_nav_row(
			"SettingsComposer",
			tr("Customize composer"),
			tr("Choose which shortcuts appear beside your draft."),
		)
	}
	if nendo.box(nendo.id("ReactionsGroup"))(settings_box()) {
		settings_group(tr("Quick reactions"))
		row := settings_row()
		row.direction = .Column
		if nendo.box(nendo.id("RowQuick"))(row) {
			row_labels(
				tr("One-tap reactions"),
				tr("Shown on the message menu. Tap one to remove it. Up to 16."),
			)
			columns := max(1, int((settings_body_width(ui) - 24) / (settings_tap_size(24) + 8)))
			// The add button takes the next grid cell instead of a row of
			// its own.
			count := len(ui.prefs.quick_reactions)
			cells := count + (count < QUICK_MAX ? 1 : 0)
			for first := 0; first < cells; first += columns {
				if nendo.box(nendo.id("QuickChoiceRow", u32(first)))({gap = 8}) {
					for i in first ..< min(first + columns, cells) {
						if i == count {
							if nendo.box(nendo.id("QuickAdd"))(
							{
								width = nendo.fixed(settings_tap_size(24)),
								height = nendo.fixed(settings_tap_size(24)),
								align = {x = .Center, y = .Center},
								color = hovered() ? HOVER : {},
								radius = rr(6),
								border = {color = FIELD_BORDER, width = bw()},
							},
							) {
								nendo.text("+", {font = FONT_BODY, size = 14, color = TEXT})
							}
							continue
						}
						emoji := ui.prefs.quick_reactions[i]
						if nendo.box(nendo.id("QuickChip", u32(i)))(
						{
							width = nendo.fixed(settings_tap_size(24)),
							height = nendo.fixed(settings_tap_size(24)),
							align = {x = .Center, y = .Center},
							color = hovered() ? HOVER : {},
							radius = rr(6),
						},
						) {
							name: string
							if code, custom := emoji_shortcode(emoji);
							   custom {name = emoji_file_for(code)}
							tex := name != "" ? custom_emoji_textures[name] : emoji_tex(emoji)
							if tex != nil {
								if nendo.box(nendo.id("QuickChipImg", u32(i)))(
								{
									width = nendo.fixed(tap_size() ? 22 : 16),
									aspect = 1,
									image = tex,
								},
								) {}
							} else {
								nendo.text(emoji, {font = FONT_BODY, size = 13, color = TEXT})
							}
						}
					}
				}
			}
		}
		settings_divider()
		if nendo.box(nendo.id("RowQuickReset"))(settings_line()) {
			row_labels(tr("Restore the default reactions"), "")
			settings_button("QuickReset", tr("Reset"))
		}
	}

	if nendo.box(nendo.id("CustomEmojiGroup"))(settings_box()) {
		settings_group(tr("Custom emoji"))
		emoji_busy := ui.emoji_sets_job != nil || ui.emoji_save != nil
		row := settings_row()
		row.direction = .Column
		if nendo.box(nendo.id("RowEmoji"))(row) {
			row_labels(tr("Uploaded emoji"), tr("Tap one, then confirm, to remove it."))
			for name, i in custom_emoji_names {
				if nendo.box(nendo.id("EmojiChip", u32(i)))(
				{
					width = nendo.grow(),
					height = nendo.fit(min = settings_tap_size(24)),
					direction = single_pane() ? .Column : .Row,
					padding = {left = 6, right = 8, top = 3, bottom = 3},
					gap = 5,
					align = {y = .Center},
					color = hovered() && !emoji_busy ? HOVER : ROW_BG,
					radius = rr(6),
				},
				) {
					if nendo.box(nendo.id("EmojiChipImg", u32(i)))(
					{
						width = nendo.fixed(18),
						height = nendo.fixed(18),
						image = custom_emoji_textures[name],
					},
					) {}
					armed_emoji :=
						!emoji_busy && ui.keys_confirm == fmt.tprintf("EmojiDelete:%s", name)
					nendo.text(
						armed_emoji ? tr("Confirm delete") : fmt.tprintf(":%s:", emoji_code(name)),
						{font = FONT_BODY, size = 12, color = armed_emoji ? DANGER : TEXT_DIM},
					)
					title, author, coordinate := emoji_source_for(name)
					if coordinate != "" {
						if nendo.box(nendo.id("EmojiSource", u32(i)))(
						{width = nendo.grow(), direction = .Column, gap = 2},
						) {
							emoji_set_text(fmt.tprintf(tr("Set: %s"), title))
							emoji_set_author(0x481000 + u32(i), author)
						}
					}
				}
			}
			settings_button("EmojiAdd", "+", emoji_busy ? TEXT_LO : TEXT)
		}
		if len(ui.emoji_staged) > 0 {
			nendo.text(
				tr("Name the shortcode. Type it in messages as :name:."),
				{font = FONT_BODY, size = 11, color = TEXT_DIM},
			)
			// Fixed-size input first: this nendo build drops a fixed sibling
			// declared after a grow sibling.
			if nendo.box(nendo.id("RowEmojiName"))(
			{
				width = nendo.grow(),
				direction = single_pane() ? .Column : .Row,
				gap = 10,
				align = {y = .Center},
			},
			) {
				settings_input(
					ui,
					"EmojiNameBox",
					&ui.emoji_name,
					"party_parrot",
					ui.emoji_save == nil && ui.focus == .EmojiName,
					single_pane() ? 0 : min(220, settings_body_width(ui) - 200),
				)
				if !emoji_busy {settings_button("EmojiSave", tr("Save"))}
				if !emoji_save_publishing(ui) {settings_button("EmojiCancel", tr("Cancel"))}
			}
			if ui.emoji_save != nil && !ui.emoji_save.canceled {
				emoji_set_text(tr("Saving your emoji..."))
				busy_bar("EmojiSaveBusy")
			}
		}
		emoji_sets_panel(ui)
	}

	if nendo.box(nendo.id("GmGroup"))(settings_box()) {
		settings_group(tr("GM button"))
		row := settings_row()
		row.direction = .Column
		if nendo.box(nendo.id("RowGm"))(row) {
			row_labels(
				tr("Your GM"),
				tr("What the GM button sends. You can use it once a day in each chat."),
			)
			settings_input(ui, "GmBox", &ui.gm_input, GM_DEFAULT, ui.focus == .Gm)
			if len(ui.gm_input) > 0 && ui.prefs.gm_text == "" {
				nendo.text(
					tr("This has no visible text, so the GM button sends GM."),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
			}
		}
	}
}

@(private)
emoji_set_text :: proc(text: string, color: nendo.Color = {}) {
	nendo.text(text, {font = FONT_BODY, size = 12, color = color.a != 0 ? color : TEXT_DIM})
}

@(private)
emoji_set_matches :: proc(set: ^Nostr_Emoji_Set, query: string) -> bool {
	if query == "" {return true}
	if strings.contains(set.sort_title, query) ||
	   strings.contains(set.author, query) ||
	   strings.contains(hex_npub(set.author), query) ||
	   strings.contains(
		   strings.to_lower(mention_label(set.author), context.temp_allocator),
		   query,
	   ) {return true}
	for item in set.items {
		if strings.contains(
			strings.to_lower(item.code, context.temp_allocator),
			query,
		) {return true}
	}
	return false
}

@(private)
emoji_spinner_kind: Model_Kind = .Spinner

@(private)
emoji_sets_spinner :: proc(id: string, index: u32 = 0) {
	if nendo.box(nendo.id(id, index))(
	{width = nendo.fixed(20), height = nendo.fixed(20), custom = &emoji_spinner_kind},
	) {}
	anim_moving += 1
}

@(private)
emoji_set_author :: proc(id: u32, author: string) {
	if nendo.box(nendo.id("EmojiSetAuthor", id))(
	{
		width = single_pane() ? nendo.grow() : nendo.fit(),
		gap = 6,
		align = {y = .Center},
		clip = {x = true, scroll = true},
	},
	) {
		emoji_set_text(tr("Author"))
		render_segs(id, []Inline_Seg{{hex = author}}, 12, TEXT, 12, true)
	}
	scrollbar(nendo.id("EmojiSetAuthor", id))
}

@(private)
emoji_sets_feedback :: proc(ui: ^Ui_State) {
	if job := ui.emoji_sets_job; job != nil {
		if nendo.box(nendo.id("EmojiSetsLoading"))(
		{width = nendo.grow(), direction = .Column, gap = 10, align = {y = .Center}},
		) {
			label := tr("Loading emoji sets...")
			if job.op == .Preview {label = tr("Loading emoji previews...")}
			if job.op == .Import {label = tr("Importing emoji...")}
			if job.op == .Add {label = fmt.tprintf(tr("Adding :%s:..."), job.code)}
			if nendo.box(nendo.id("EmojiSetsLoadLabel"))(
			{width = nendo.grow(), gap = 10, align = {y = .Center}},
			) {
				emoji_sets_spinner("EmojiSetsSpinner")
				emoji_set_text(label)
			}
			if job.op == .Browse {
				busy_bar("EmojiSetsBusy")
			} else {
				total := sync.atomic_load(&job.total)
				progress := sync.atomic_load(&job.progress)
				if total >
				   0 {emoji_set_text(fmt.tprintf(tr("%d of %d processed"), progress, total))}
				if nendo.box(nendo.id("EmojiSetsTrack"))(
				{width = nendo.grow(), height = nendo.fixed(3), color = ROW_BG},
				) {
					if nendo.box(nendo.id("EmojiSetsFill"))(
					{
						width = nendo.percent(
							total > 0 ? clamp(f32(progress) / f32(total), 0, 1) : 0,
						),
						height = nendo.fixed(3),
						color = ACCENT,
					},
					) {}
					if hovered() {tooltip(fmt.tprintf(tr("%d of %d processed"), progress, total))}
				}
			}
		}
	}
	if ui.emoji_sets_error != "" {emoji_set_text(tr(ui.emoji_sets_error), DANGER)}
	if ui.emoji_sets_notice != "" {emoji_set_text(ui.emoji_sets_notice, ACCENT)}
}

@(private)
emoji_sets_panel :: proc(ui: ^Ui_State) {
	busy := ui.emoji_sets_job != nil
	import_busy := busy || ui.emoji_save != nil
	if ui.emoji_sets_selected < 0 {
		settings_button(
			"EmojiSetsBrowse",
			ui.emoji_sets_open ? tr("Hide emoji sets") : tr("Browse emoji sets"),
			busy ? TEXT_DIM : nendo.Color{},
		)
	}
	if !ui.emoji_sets_open {return}
	if nendo.box(nendo.id("EmojiSetsPanel"))(
	{width = nendo.grow(), direction = .Column, gap = 12},
	) {
		index := ui.emoji_sets_selected
		selected := index >= 0 && index < len(ui.emoji_sets)
		if !selected {
			emoji_sets_order(ui)
			settings_input(
				ui,
				"EmojiSetsQuery",
				&ui.emoji_sets_query,
				tr("Search or paste a link"),
				ui.focus == .EmojiSetsQuery,
			)
			emoji_set_text(
				tr(
					"Search by title, author, or shortcode. To look up a set, paste its share link or the address from that link, then choose Refresh.",
				),
			)
			if nendo.box(nendo.id("EmojiSetsToolbar"))(
			{
				width = nendo.grow(),
				direction = single_pane() ? .Column : .Row,
				gap = 12,
				align = {y = .Center},
			},
			) {
				settings_button("EmojiSetsRefresh", tr("Refresh"), busy ? TEXT_DIM : nendo.Color{})
				emoji_set_text(
					ui.prefs.emoji_contacts_only ? tr("Sort: A-Z") : tr("Sort: Contacts first, then A-Z"),
				)
			}
			emoji_set_text(
				tr("Recent sets from your event-fetch relays. Previews contact image hosts."),
			)
			emoji_sets_feedback(ui)
			if nendo.box(nendo.id("EmojiSetsContactFilter"))(settings_row()) {
				settings_check(
					"TgEmojiContacts",
					ui.prefs.emoji_contacts_only,
					tr("Contacts only"),
					"",
				)
			}
			query := strings.to_lower(
				strings.trim_space(string(ui.emoji_sets_query[:])),
				context.temp_allocator,
			)
			matched := 0
			matches: [EMOJI_SET_LIMIT]int
			for i in ui.emoji_sets_order {
				if !emoji_set_matches(&ui.emoji_sets[i], query) {continue}
				matches[matched] = i; matched += 1
			}
			pages := max(1, (matched + 3) / 4)
			ui.emoji_sets_page = clamp(ui.emoji_sets_page, 0, pages - 1)
			first := ui.emoji_sets_page * 4
			for i in matches[first:min(first + 4, matched)] {
				set := &ui.emoji_sets[i]
				if nendo.box(nendo.id("EmojiSetRow", u32(i)))(
				{
					width = nendo.grow(),
					height = single_pane() ? nendo.fit(min = 88) : nendo.fixed(88),
					direction = single_pane() ? .Column : .Row,
					padding = nendo.pad(12),
					gap = 14,
					align = {y = .Center},
					color = hovered() && !busy ? HOVER : ROW_BG,
					radius = rr(8),
					border = {color = FIELD_BORDER, width = bw()},
				},
				) {
					if nendo.box(nendo.id("EmojiSetCover", u32(i)))(
					{
						width = nendo.fixed(48),
						height = nendo.fixed(48),
						align = {x = .Center, y = .Center},
						color = PANEL,
						radius = rr(6),
					},
					) {
						texture: ^rl.Texture2D
						for item in set.items {if item.texture != nil {texture = item.texture; break}}
						if texture != nil {
							if nendo.box(nendo.id("EmojiSetCoverImage", u32(i)))(
							{
								width = nendo.fixed(40),
								height = nendo.fixed(40),
								image = texture,
								aspect = 1,
							},
							) {}
						} else if !set.cover_done ||
						   (ui.emoji_sets_cover != nil && ui.emoji_sets_cover.index == i) {
							emoji_sets_spinner("EmojiSetCoverSpinner", u32(i))
						} else {
							emoji_set_text("?")
							if hovered() {tooltip(tr("No preview available"))}
						}
					}
					if nendo.box(nendo.id("EmojiSetRowBody", u32(i)))(
					{width = nendo.grow(), direction = .Column, gap = 8},
					) {
						nendo.text(
							text_ellipsis(
								set.title,
								settings_body_width(ui) - 130,
								FONT_TITLE,
								14,
							),
							{font = FONT_TITLE, size = 14, color = TEXT, wrap = .None},
						)
						if nendo.box(nendo.id("EmojiSetRowMeta", u32(i)))(
							settings_choices(nendo.id("EmojiSetRowMeta", u32(i))),
						) {
							emoji_set_author(0x480000 + u32(i), set.author)
							emoji_set_text(fmt.tprintf(tr("%d emoji"), len(set.items)))
						}
					}
				}
			}
			if matched == 0 &&
			   !busy {emoji_set_text(len(ui.emoji_sets) == 0 ? tr("No emoji sets found. Refresh to try again, or check your event-fetch relays.") : tr("No emoji sets match your search."))}
			if pages > 1 do if nendo.box(nendo.id("EmojiSetsPages"))(settings_choices(nendo.id("EmojiSetsPages"))) {
				settings_button("EmojiSetsPrev", tr("Previous"), ui.emoji_sets_page == 0 ? TEXT_DIM : nendo.Color{})
				emoji_set_text(fmt.tprintf(tr("Page %d of %d"), ui.emoji_sets_page + 1, pages))
				settings_button("EmojiSetsNext", tr("Next"), ui.emoji_sets_page + 1 == pages ? TEXT_DIM : nendo.Color{})
			}
			return
		}
		set := &ui.emoji_sets[index]
		settings_button("EmojiSetsBack", tr("Back to sets"), busy ? TEXT_DIM : nendo.Color{})
		nendo.text(
			text_ellipsis(set.title, settings_body_width(ui) - 48, FONT_TITLE, 18),
			{font = FONT_TITLE, size = 18, color = TEXT, wrap = .None},
		)
		if hovered() {tooltip(fmt.tprintf("%s\n%s", set.title, set.coordinate))}
		emoji_set_author(0x482000, set.author)
		emoji_set_text(fmt.tprintf(tr("%d emoji"), len(set.items)))
		if set.description !=
		   "" {emoji_set_text(text_ellipsis(set.description, settings_body_width(ui) - 48, FONT_BODY, 12))}
		if nendo.box(nendo.id("EmojiSetActions"))(settings_choices(nendo.id("EmojiSetActions"))) {
			settings_button(
				"EmojiSetsImport",
				tr("Import set"),
				import_busy ? TEXT_DIM : nendo.Color{},
			)
			if hovered() {tooltip(tr("Existing shortcodes are never replaced."))}
			settings_button(
				"EmojiSetsPreview",
				tr("Reload previews"),
				busy ? TEXT_DIM : nendo.Color{},
			)
		}
		emoji_sets_feedback(ui)
		ART_SIZE :: f32(40)
		TILE_GAP :: 6
		LABEL_SIZE :: u16(11)
		import_size := settings_tap_size(22)
		label_height := rl.MeasureTextLine(FONT_BODY, LABEL_SIZE, ":", 0).y
		if nendo.box(nendo.id("EmojiSetGrid"))(
		{
			width = nendo.grow(),
			gap = 8,
			grid = {
				min_cell_width = max(92, ART_SIZE + TILE_GAP + import_size),
				row_height = max(84, max(ART_SIZE, import_size) + TILE_GAP + label_height),
			},
		},
		) {
			for &item, i in set.items {
				if nendo.box(nendo.id("EmojiSetCell", u32(i)))(
				{
					direction = .Column,
					gap = TILE_GAP,
					align = {x = .Center, y = .Center},
					color = ROW_BG,
					radius = rr(6),
				},
				) {
					if nendo.box(nendo.id("EmojiSetTileTools", u32(i)))(
					{gap = TILE_GAP, align = {y = .Center}},
					) {
						if nendo.box(nendo.id("EmojiSetArt", u32(i)))(
						{
							width = nendo.fixed(ART_SIZE),
							height = nendo.fixed(ART_SIZE),
							align = {x = .Center, y = .Center},
						},
						) {
							if item.texture != nil {
								if nendo.box(nendo.id("EmojiSetImage", u32(i)))(
								{
									width = nendo.fixed(ART_SIZE),
									height = nendo.fixed(ART_SIZE),
									image = item.texture,
									aspect = 1,
								},
								) {}
							} else if busy &&
							   ui.emoji_sets_job.op == .Preview &&
							   !item.preview_done {
								emoji_sets_spinner("EmojiSetItemSpinner", u32(i))
							} else {emoji_set_text("?")}
						}
						if nendo.box(nendo.id("EmojiSetImportItem", u32(i)))(
						{
							width = nendo.fixed(import_size),
							height = nendo.fixed(import_size),
							align = {x = .Center, y = .Center},
							color = import_busy ? ROW_BG : (hovered() ? ACCENT_DIM : ACCENT),
							radius = rr(5),
						},
						) {
							if busy &&
							   ui.emoji_sets_job.op == .Import &&
							   ui.emoji_sets_job.item_index == i {
								emoji_sets_spinner("EmojiSetImportSpinner", u32(i))
							} else {nendo.text(
									"+",
									{
										font = FONT_TITLE,
										size = 16,
										color = import_busy ? TEXT_DIM : ink_on(ACCENT),
									},
								)}
							if hovered() {tooltip(fmt.tprintf(tr("Import :%s:"), item.code))}
						}
					}
					nendo.text(
						text_ellipsis(fmt.tprintf(":%s:", item.code), 80, FONT_BODY, LABEL_SIZE),
						{font = FONT_BODY, size = LABEL_SIZE, color = TEXT_DIM, wrap = .None},
					)
					if hovered() {tooltip(fmt.tprintf(":%s:", item.code))}
				}
			}
		}
	}
}

locale_label :: proc(code: string) -> string {
	for pair in LOCALES {
		if pair[0] == code {
			return pair[1]
		}
	}
	return "English"
}

// ── Appearance ──────────────────────────────────────────────────────

SCROLL_SPEEDS := []int{100, 150, 200, 300}
SCROLL_SPEED_LABELS := []string{"1x", "1.5x", "2x", "3x"}

BODY_FONT_DELTAS := []int{-2, 0, 2}
BODY_FONT_LABELS := []string{N_("Small"), N_("Default"), N_("Large")}

@(private)
THEME_PREVIEW_DELAY :: f64(0.12)

@(private)
Theme_Preview_End :: enum {
	Restore,
	Commit,
}

// Browsing changes the live tokens, never the committed slot or preferences.
// apply_theme restores the entire pack, including font and structural metrics.
@(private)
settings_theme_preview_reset :: proc(ui: ^Ui_State, end: Theme_Preview_End = .Restore) {
	if end == .Restore && ui.theme_preview_active {
		apply_theme(ui.theme, ui.accent)
		clear(&anim_cols)
		anim_moving += 1
	}
	ui.theme_preview_active = false
	ui.theme_candidate = -1
	ui.theme_candidate_since = 0
}

// Run before layout as well as page input: palette commands and other modals
// can leave Settings without passing through its own navigation handler.
@(private)
settings_theme_preview_guard :: proc(ui: ^Ui_State) {
	if !ui.theme_preview_active && ui.theme_candidate < 0 {return}
	if ui.page != .Settings ||
	   ui.settings_section != .Appearance ||
	   !ui.settings_gallery ||
	   ui.add_account_open ||
	   ui.focus == .SettingsSearch ||
	   modal_open(ui) {
		settings_theme_preview_reset(ui)
	}
}

@(private)
settings_theme_preview_hover :: proc(ui: ^Ui_State) {
	candidate := -1
	for _, i in theme_packs {
		if nendo.pointer_over(nendo.id("ThemeOpt", u32(i))) {
			candidate = i
			break
		}
	}
	if candidate < 0 {
		settings_theme_preview_reset(ui)
		return
	}
	now := rl.GetTime()
	if candidate != ui.theme_candidate {
		ui.theme_candidate = candidate
		ui.theme_candidate_since = now
	}
	if ui.theme_preview_active && ui.theme_preview == candidate {return}
	deadline := ui.theme_candidate_since + THEME_PREVIEW_DELAY
	if now < deadline {
		frame_deadline = min(frame_deadline, deadline)
		return
	}
	apply_theme(candidate, ui.accent)
	clear(&anim_cols)
	ui.theme_preview = candidate
	ui.theme_preview_active = true
	anim_moving += 1 // present the new palette before the idle wait
}

// The gallery's stable face: the committed pack's own bundled family, or
// `fallback` when it ships none. Hover previews swap the app's font
// aliases; this reads the committed slot, so the gallery never reflows
// under the pointer while it still speaks the chosen theme's type.
@(private)
gallery_font :: proc(ui: ^Ui_State, fallback: u16) -> u16 {
	if len(theme_packs) == 0 || ui.prefs.theme_font_disabled {
		return fallback
	}
	face := theme_font_stack(theme_packs[active_theme(ui)].font, .Title)
	return face == FONT_TITLE ? fallback : face
}

@(private)
theme_collection_header :: proc(ui: ^Ui_State, collection: Theme_Collection) {
	if nendo.box(nendo.id("ThemeCollection", u32(collection)))(
	{width = nendo.grow(), height = nendo.fixed(30), align = {y = .Center}},
	) {
		label := "White Noise"
		switch collection {
		case .White_Noise:
		case .Sidecar:
			label = "Sidecar"
		case .Custom:
			label = tr("Your themes")
		case .System:
			label = tr("System")
		}
		nendo.text(label, {font = gallery_font(ui, FONT_GALLERY_BOLD), size = 15, color = TEXT})
	}
}

// Keyboard labels outlive a frame; nendo still uses the stable indexed tile IDs.
@(private)
theme_tile_keys: [dynamic]string
@(private)
theme_control_order: [dynamic]string

@(private)
THEME_ACCENT_KEYS := [5]string {
	"ThemeAccent0",
	"ThemeAccent1",
	"ThemeAccent2",
	"ThemeAccent3",
	"ThemeAccent4",
}

@(private)
theme_gallery_collection :: proc(i: int) -> Theme_Collection {
	pack := &theme_packs[i]
	return i == system_theme_index ? .System : (pack.custom ? .Custom : pack.collection)
}

@(private)
theme_gallery_visible :: proc(ui: ^Ui_State, i: int) -> bool {
	return i == system_theme_index || theme_packs[i].tone == ui.theme_tone
}

@(private)
theme_tone_button :: proc(ui: ^Ui_State, tone: Theme_Tone, id, label: string) {
	append(&theme_control_order, id)
	selected := ui.theme_tone == tone
	if nendo.box(nendo.id(id))(
	{
		width = nendo.grow(max = 90),
		height = nendo.fixed(34),
		align = {x = .Center, y = .Center},
		color = selected ? SELECTED : (hovered() ? HOVER : CARD),
		border = {
			color = kb_focus == id || selected ? ACCENT : FIELD_BORDER,
			width = {2, 2, 2, 2, 0},
		},
		radius = rr(6),
	},
	) {
		nendo.text(label, {font = gallery_font(ui, FONT_GALLERY_BOLD), size = 13, color = TEXT})
	}
}

@(private)
theme_gallery_tile :: proc(ui: ^Ui_State, i: int) {
	pack := &theme_packs[i]
	append(&theme_control_order, theme_tile_keys[i])
	selected := ui.theme == i
	accent := pack.accent_base[ui.accent]
	if nendo.box(nendo.id("ThemeOpt", u32(i)))(
	{
		direction = .Column,
		padding = nendo.pad(4),
		gap = 4,
		color = pack.panel,
		border = {
			color = selected || kb_focus == theme_tile_keys[i] ? ACCENT : (hovered() ? TEXT_DIM : FIELD_BORDER),
			width = {2, 2, 2, 2, 0},
		},
		radius = rr(8),
	},
	) {
		if nendo.box(nendo.id("ThemeOptArtwork", u32(i)))(
		{
			width = nendo.grow(),
			height = nendo.fixed(108),
			padding = nendo.pad(8),
			gap = 8,
			color = pack.bg,
			image = pack.wallpaper,
			radius = nendo.radius(4 * pack.r_scale),
		},
		) {
			if nendo.box(nendo.id_local("MiniRail"))(
			{
				width = nendo.fixed(22),
				height = nendo.grow(),
				direction = .Column,
				padding = nendo.pad(5),
				gap = 5,
				color = pack.rail,
				radius = nendo.radius(3 * pack.r_scale),
			},
			) {
				for n in 0 ..< 3 {
					if nendo.box(nendo.id_local("MiniAvatar", u32(n)))(
					{
						width = nendo.fixed(12),
						height = nendo.fixed(12),
						color = n == 0 ? accent : pack.panel_2,
						radius = nendo.radius(6 * pack.r_scale),
					},
					) {}
				}
			}
			if nendo.box(nendo.id_local("MiniChat"))(
			{width = nendo.grow(), height = nendo.grow(), direction = .Column, gap = 6},
			) {
				if nendo.box(nendo.id_local("MiniReceived"))(
				{
					width = nendo.grow(),
					height = nendo.fixed(36),
					direction = .Column,
					padding = nendo.pad(6),
					gap = 4,
					color = pack.plate,
					radius = nendo.radius(4 * pack.r_scale),
				},
				) {
					if nendo.box(nendo.id_local("MiniAuthor"))(
					{width = nendo.fixed(28), height = nendo.fixed(3), color = accent},
					) {}
					if nendo.box(nendo.id_local("MiniLine"))(
					{width = nendo.grow(), height = nendo.fixed(3), color = pack.text_mid},
					) {}
					if nendo.box(nendo.id_local("MiniShortLine"))(
					{width = nendo.fixed(36), height = nendo.fixed(3), color = pack.text_lo},
					) {}
				}
				if nendo.box(nendo.id_local("MiniSent"))(
				{
					width = nendo.grow(),
					height = nendo.fixed(22),
					padding = nendo.pad(6),
					align = {x = .Right},
					color = pack.accent_surface[ui.accent],
					radius = nendo.radius(4 * pack.r_scale),
				},
				) {
					if nendo.box(nendo.id_local("MiniSentLine"))(
					{width = nendo.fixed(36), height = nendo.fixed(3), color = pack.text_mid},
					) {}
				}
				if nendo.box(nendo.id_local("MiniComposer"))(
				{
					width = nendo.grow(),
					height = nendo.grow(),
					color = pack.field,
					radius = nendo.radius(3 * pack.r_scale),
				},
				) {}
			}
		}
		if nendo.box(nendo.id("ThemeOptTitle", u32(i)))(
		{
			width = nendo.grow(),
			height = nendo.fixed(40),
			padding = {left = 6, right = 6},
			gap = 6,
			align = {y = .Center},
			color = CARD,
		},
		) {
			if nendo.box(nendo.id_local("TitleText"))(
			{width = nendo.grow(), direction = .Column, gap = 3},
			) {
				nendo.text(
					pack.custom ? pack.name : tr(pack.name),
					{font = FONT_TITLE, size = 13, color = TEXT},
				)
				if selected && theme_gallery_collection(i) == .Sidecar {
					if nendo.box(nendo.id("ThemeTileNotice", u32(i)))({}) {
						nendo.text(
							tr("Theme from Sidecar by dmnyc."),
							{font = FONT_BODY, size = 9, color = TEXT_DIM},
						)
					}
				}
			}
			if selected {
				if nendo.box(nendo.id("ThemeOptCheck", u32(i)))(
				{
					width = nendo.fixed(18),
					height = nendo.fixed(18),
					align = {x = .Center, y = .Center},
					color = accent,
					radius = rr(9),
				},
				) {
					nendo.text(
						ICON_CHECK,
						{font = FONT_ICON, size = 11, color = pack.on_accent[ui.accent]},
					)
				}
			}
		}
	}
}

@(private)
settings_theme_gallery :: proc(ui: ^Ui_State) {
	for len(theme_tile_keys) < len(theme_packs) {
		append(&theme_tile_keys, fmt.aprintf("ThemeOpt%d", len(theme_tile_keys)))
	}
	if nendo.box(nendo.id("RowTheme"))({width = nendo.grow(), direction = .Column, gap = 12}) {
		nendo.text(
			tr("Theme"),
			{font = gallery_font(ui, FONT_GALLERY_BOLD), size = 20, color = TEXT},
		)
		nendo.text(
			tr("Pick the whole app's look."),
			{font = gallery_font(ui, FONT_GALLERY_TITLE), size = 12, color = TEXT_DIM},
		)
		nendo.text(
			tr("Show dark or light themes."),
			{font = FONT_BODY, size = 12, color = TEXT_DIM},
		)
		if nendo.box(nendo.id("ThemeToneFilters"))({width = nendo.grow(), gap = 8}) {
			theme_tone_button(ui, .Dark, "ThemeToneDark", tr("Dark"))
			theme_tone_button(ui, .Light, "ThemeToneLight", tr("Light"))
		}
		if nendo.box(nendo.id("ThemeSelectedName"))(
		{width = nendo.grow(), direction = .Column, gap = 4},
		) {
			selected := active_theme(ui)
			if len(theme_packs) > 0 {
				pack := &theme_packs[selected]
				name := pack.custom ? pack.name : tr(pack.name)
				font := gallery_font(ui, FONT_GALLERY_BOLD)
				nendo.text(
					text_ellipsis(name, settings_body_width(ui), font, 14),
					{font = font, size = 14, color = TEXT, wrap = .None},
				)
			}
			if len(theme_packs) > 0 && theme_gallery_collection(selected) == .Sidecar {
				if nendo.box(nendo.id("ThemeSourceNotice"))({width = nendo.grow()}) {
					nendo.text(
						tr("Theme from Sidecar by dmnyc."),
						{font = gallery_font(ui, FONT_GALLERY_TITLE), size = 11, color = TEXT_DIM},
					)
				}
			}
		}
		for collection in ([]Theme_Collection{.System, .White_Noise, .Sidecar, .Custom}) {
			first := -1
			for _, i in theme_packs {
				if theme_gallery_collection(i) == collection && theme_gallery_visible(ui, i) {
					first = i
					break
				}
			}
			if first < 0 {continue}
			theme_collection_header(ui, collection)
			if nendo.box(nendo.id("ThemeGalleryGrid", u32(collection)))(
			{
				width = nendo.grow(),
				gap = 12,
				grid = {min_cell_width = single_pane() ? 120 : 184, row_height = 160},
			},
			) {
				for i in first ..< len(theme_packs) {
					if theme_gallery_collection(i) != collection ||
					   !theme_gallery_visible(ui, i) {continue}
					theme_gallery_tile(ui, i)
				}
			}
		}
	}
}


// ── Modals ──────────────────────────────────────────────────────────

lang_modal :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("LangModal"))(
	{
		direction = .Column,
		width = nendo.fixed(modal_w(nendo.id("LangModal"), 280)),
		height = nendo.fit(max = modal_h(1200)),
		padding = nendo.pad(16),
		gap = 6,
		floating = {
			attach_to = .Root,
			z = 11,
			offset = {0, rise(nendo.id("LangModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
		color = CARD,
		clip = {y = true, scroll = true},
		radius = rr(12),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		if nendo.box(nendo.id("LangHead"))({width = nendo.grow(), align = {y = .Center}}) {
			nendo.text(tr("Interface language"), {font = FONT_TITLE, size = 16, color = TEXT})
			if nendo.box(nendo.id("LangHeadGap"))({width = nendo.grow()}) {}
			if nendo.box(nendo.id("LangClose"))(
			{
				width = nendo.fixed(settings_tap_size(24)),
				height = nendo.fixed(settings_tap_size(24)),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(6),
			},
			) {
				nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
			}
		}
		for pair, i in LOCALES {
			active := ui.prefs.locale == pair[0]
			if nendo.box(nendo.id("LangOpt", u32(i)))(
			{
				width = nendo.grow(),
				height = nendo.fit(min = settings_tap_size(32)),
				padding = nendo.pad(10),
				gap = 8,
				align = {y = .Center},
				color = active ? SELECTED : (hovered() ? HOVER : {}),
				radius = rr(8),
			},
			) {
				nendo.text(pair[1], {font = FONT_BODY, size = 13, color = active ? ACCENT : TEXT})
				if active {
					nendo.text(ICON_CHECK, {font = FONT_ICON, size = 11, color = ACCENT})
				}
			}
		}
	}
	scrollbar(nendo.id("LangModal"), 12)
}

SHORTCUTS := [][2]string {
	{"Enter", N_("Send the message or save the edit")},
	{"Shift + Enter", N_("Insert a new line")},
	{"↑", N_("Edit your last message (empty composer)")},
	{"Esc", N_("Cancel edit / reply, close panels")},
	{"Ctrl + K", N_("Search everywhere")},
	{"Ctrl + P", N_("Command palette")},
	{"↑ / ↓", N_("Highlight chats (overview)")},
	{"Enter", N_("Open highlighted chat (overview)")},
	{"Ctrl + Tab", N_("Next chat")},
	{"Ctrl + Shift + Tab", N_("Previous chat")},
	{"Ctrl + Shift + ↓", N_("Next chat")},
	{"Ctrl + Shift + ↑", N_("Previous chat")},
	{"Ctrl + +", N_("Zoom in")},
	{"Ctrl + -", N_("Zoom out")},
	{"Ctrl + 0", N_("Reset zoom")},
	{"← / →", N_("Previous / next in the media viewer")},
	{N_("Right click"), N_("Message menu")},
}

shortcuts_modal :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("ShortModal"))(
	{
		direction = .Column,
		width = nendo.fixed(modal_w(nendo.id("ShortModal"), 340)),
		height = nendo.fit(max = modal_h(1200)),
		padding = nendo.pad(16),
		gap = 8,
		floating = {
			attach_to = .Root,
			z = 11,
			offset = {0, rise(nendo.id("ShortModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
		color = CARD,
		radius = rr(12),
		border = {color = ELEVATED_BORDER, width = bw()},
	},
	) {
		if nendo.box(nendo.id("ShortHead"))({width = nendo.grow(), align = {y = .Center}}) {
			nendo.text(tr("Keyboard shortcuts"), {font = FONT_TITLE, size = 16, color = TEXT})
			if nendo.box(nendo.id("ShortHeadGap"))({width = nendo.grow()}) {}
			if nendo.box(nendo.id("ShortClose"))(
			{
				width = nendo.fixed(settings_tap_size(24)),
				height = nendo.fixed(settings_tap_size(24)),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(6),
			},
			) {
				nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
			}
		}
		if rl.HasTouch() {
			nendo.text(
				tr("With a keyboard connected"),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
		}
		if nendo.box(nendo.id("ShortList"))(
		{
			width = nendo.grow(),
			height = nendo.fit(max = max(44, modal_h(1200) - 130)),
			direction = .Column,
			gap = 14,
			clip = {y = true, scroll = true},
		},
		) {
			for entry, i in SHORTCUTS {
				pair := entry
				if rl.HasTouch() && pair[0] == N_("Right click") {continue}
				if i == 0 {
					if ui.prefs.enter_inserts_newline {
						pair[0] = composer_submit_chord()
					} else if rl.HasTouch() {
						continue
					}
				} else if i == 1 && (ui.prefs.enter_inserts_newline || rl.HasTouch()) {
					pair[0] = "Enter"
				}
				if nendo.box(nendo.id("ShortRow", u32(i)))(
				{
					width = nendo.grow(),
					direction = single_pane() ? .Column : .Row,
					gap = single_pane() ? 3 : 10,
					align = {y = .Center},
				},
				) {
					if single_pane() {
						nendo.text(tr(pair[1]), {font = FONT_BODY, size = 12, color = TEXT_DIM})
						nendo.text(tr(pair[0]), {font = FONT_MONO, size = 12, color = ACCENT})
					} else {
						nendo.text(tr(pair[0]), {font = FONT_MONO, size = 12, color = ACCENT})
						if nendo.box(nendo.id("ShortRowGap", u32(i)))({width = nendo.grow()}) {}
						nendo.text(tr(pair[1]), {font = FONT_BODY, size = 12, color = TEXT_DIM})
					}
				}
			}
		}
	}
	scrollbar(nendo.id("ShortList"), 12)
}

human_size :: proc(n: i64) -> string {
	switch {
	case n >= 1_000_000:
		return fmt.tprintf("%.1f MB", f64(n) / 1_000_000)
	case n >= 1_000:
		return fmt.tprintf("%.1f KB", f64(n) / 1_000)
	}
	return fmt.tprintf("%d B", n)
}

// ── System hooks ────────────────────────────────────────────────────

// Shell text is internal code; user-controlled arguments always go through
// shell_quote or spawn_argv, not the language's string-literal formatter.
@(private)
shell_quote :: proc(value: string) -> string {
	replacement := "'\\''"
	when ODIN_OS == .Windows {replacement = "''"}
	escaped, _ := strings.replace_all(value, "'", replacement, context.temp_allocator)
	return fmt.tprintf("'%s'", escaped)
}

@(private)
spawn_cmd :: proc(cmdline: string) {
	when ODIN_OS == .Windows {
		wide := windows.utf8_to_utf16(cmdline)
		encoded := base64.encode(
			([^]u8)(raw_data(wide))[:len(wide) * 2],
			allocator = context.temp_allocator,
		)
		params := windows.utf8_to_wstring(
			fmt.tprintf("-NoProfile -NonInteractive -EncodedCommand %s", encoded),
		)
		windows.ShellExecuteW(nil, nil, windows.utf8_to_wstring("powershell.exe"), params, nil, 0)
	} else {
		_, out, errout, _ := host_process_exec(
			{command = {"sh", "-c", fmt.tprintf("(%s) >/dev/null 2>&1 &", cmdline)}},
			context.allocator,
		)
		delete(out)
		delete(errout)
	}
}

@(private)
spawn_argv :: proc(args: []string) {
	command := strings.builder_make(context.temp_allocator)
	when ODIN_OS == .Windows {strings.write_string(&command, "& ")}
	for arg, i in args {
		if i > 0 {strings.write_byte(&command, ' ')}
		strings.write_string(&command, shell_quote(arg))
	}
	spawn_cmd(strings.to_string(command))
}

@(private)
open_external :: proc(target: string) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if !sdl.OpenURL(strings.clone_to_cstring(target, context.temp_allocator)) {
			set_status(
				g_ui,
				fmt.aprintf(tr("Couldn't open %s. Please try again."), target),
				.Error,
			)
		}
	} else when ODIN_OS == .Windows {
		windows.ShellExecuteW(nil, nil, windows.utf8_to_wstring(target), nil, nil, 1)
	} else when ODIN_OS == .Darwin {
		spawn_argv({"open", "--", target})
	} else {
		spawn_argv({"xdg-open", target})
	}
}

// Use each desktop's user-level launch-at-login mechanism. Relocating an
// unpacked app requires toggling this setting again.
apply_autostart :: proc(on: bool) {
	exe := executable_path(target = .Launch)
	if exe == "" {return}
	when ODIN_OS == .Windows {
		key := `HKCU:\Software\Microsoft\Windows\CurrentVersion\Run`
		if on {
			spawn_cmd(
				fmt.tprintf(
					"New-Item -Path %s -Force | Out-Null; Set-ItemProperty -Path %s -Name WhiteNoise -Value %s",
					shell_quote(key),
					shell_quote(key),
					shell_quote(fmt.tprintf("\"%s\"", exe)),
				),
			)
		} else {
			spawn_cmd(
				fmt.tprintf(
					"Remove-ItemProperty -Path %s -Name WhiteNoise -ErrorAction SilentlyContinue",
					shell_quote(key),
				),
			)
		}
	} else when ODIN_OS == .Darwin {
		home, err := os.user_home_dir(context.temp_allocator)
		if err != nil {return}
		dir := fmt.tprintf("%s/Library/LaunchAgents", home)
		path := fmt.tprintf("%s/org.whitenoise.desktop.plist", dir)
		if !on {os.remove(path); return}
		os.make_directory_all(dir)
		entry := fmt.tprintf(
			"<?xml version=\"1.0\" encoding=\"UTF-8\"?><!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\"><plist version=\"1.0\"><dict><key>Label</key><string>org.whitenoise.desktop</string><key>ProgramArguments</key><array><string>%s</string></array><key>RunAtLoad</key><true/></dict></plist>",
			html_esc(exe),
		)
		_ = os.write_entire_file(path, transmute([]u8)entry)
	} else {
		cfg, err := os.user_config_dir(context.temp_allocator)
		if err != nil {return}
		dir := fmt.tprintf("%s/autostart", cfg)
		path := fmt.tprintf("%s/%s.desktop", dir, APP_DATA_NAME)
		if !on {os.remove(path); return}
		os.make_directory_all(dir)
		// Desktop Entry Exec uses its own quoting, not shell quoting.
		escaped, _ := strings.replace_all(exe, "\\", "\\\\", context.temp_allocator)
		for ch in ([]string{"\"", "`", "$"}) {
			escaped, _ = strings.replace_all(
				escaped,
				ch,
				fmt.tprintf("\\%s", ch),
				context.temp_allocator,
			)
		}
		escaped, _ = strings.replace_all(escaped, "%", "%%", context.temp_allocator)
		entry := fmt.tprintf(
			"[Desktop Entry]\nType=Application\nName=%s\nExec=\"%s\"\n",
			WIN_TITLE,
			escaped,
		)
		_ = os.write_entire_file(path, transmute([]u8)entry)
	}
}

// Message-body text size, the default 14px plus the prefs delta.
BODY_FS: u16 = 14

apply_zoom :: proc(ui: ^Ui_State) {
	ui.prefs.zoom_pct = clamp(ui.prefs.zoom_pct, 50, 200)
	// The base is the window's, not a constant: a phone-width window
	// magnifies less so the layout still gets MIN_UNITS across. The
	// pref stays a multiplier on top, so 100% means "this window's
	// natural size" everywhere.
	// A touch screen sizes from its short side, so rotating a phone keeps
	// the same text size and landscape gains room instead of magnifying.
	base := rl.GetScreenWidth()
	if rl.HasTouch() && rl.GetScreenHeight() > 0 {base = min(base, rl.GetScreenHeight())}
	scale: f32 = 1
	when ODIN_PLATFORM_SUBTARGET == .Android {
		// SDL reports Android window dimensions in pixels.
		scale = max(sdl.GetDisplayContentScale(sdl.GetPrimaryDisplay()), 1)
		base = i32(f32(base) / scale)
	}
	zoom := zoom_for_width(base) * scale * f32(ui.prefs.zoom_pct) / 100
	changed := zoom != UI_ZOOM
	UI_ZOOM = zoom
	// A zoom change is a geometry discontinuity: re-bake glyphs at the
	// new density, re-measure text, and drop eased values so nothing
	// glides in from coordinates that no longer exist. Skipped at boot
	// (app_started == 0): the window and nendo aren't up yet, and the
	// boot path sets the scale itself.
	if changed && app_started != 0 {
		refresh_ui_scale()
		anim_snap_all()
		nendo.reset_measure_cache()
	}
	BODY_FS = u16(14 + clamp(ui.prefs.body_font, -4, 8))
}

// ── Interactions ────────────────────────────────────────────────────

flip :: proc(ui: ^Ui_State, flag: ^bool) {
	flag^ = !flag^
	save_settings(ui)
}

// Activate the same control from a click or the keyboard.
@(private)
settings_flip :: proc(ui: ^Ui_State, client: ^marmot.Client, id: string) {
	if settings_nav_action(ui, client, id) {return}
	if ui.settings_section == .Privacy && storage_retention(ui, id) {return}
	if ui.settings_section == .Help {
		for link in SETTINGS_TROUBLESHOOTERS {
			if id != link.label {continue}
			settings_open(ui, client, link.section, anchor = link.anchor)
			return
		}
	}
	switch id {
	case "SettingsComposer":
		settings_open(ui, client, .Composer, anchor = "ComposerSettings", jump = .Keep_Search)
	case "TgEnterNewline":
		ui.prefs.enter_inserts_newline = !ui.prefs.enter_inserts_newline
		save_settings(ui, background = true)
	case "SettingsFolderNew":
		folder_board_create(ui)
	case "SettingsFolderRestore":
		if folder_restore_defaults(ui) {save_settings(ui)}
	case "SettingsLinkedDevices":
		settings_open(ui, client, .Devices, jump = .Keep_Search)
	case "SettingsEditProfile":
		settings_edit_profile(ui, client)
	case "VaultPwBtn":
		vault_pw_begin(ui)
	case "SettingsCopyNpub", "SettingsShowNpub":
		keys_public_action(ui, id)
	case "SettingsAgents":
		settings_open(ui, client, .Agents, jump = .Keep_Search)
	case "SettingsDebug":
		settings_open(ui, client, .Debug, jump = .Keep_Search)
	case "SettingsKP":
		settings_open(ui, client, .KP, jump = .Keep_Search)
	case "SettingsMuteHelp":
		settings_open(ui, client, .Mute, jump = .Keep_Search)
	case "SupportChat":
		open_support_chat(ui, client)
	case "ShortcutsView":
		ui.shortcuts_open = true
	case "LangChange":
		ui.lang_open = true
	case "TgSocks5":
		if ui.socks5_job != nil {return}
		ui.socks5_enabled = !ui.socks5_enabled
		ui.socks5_saved = false
		ui.focus = .Socks5
	case "TgSocks5Auth":
		if ui.socks5_job != nil {return}
		ui.socks5_auth = !ui.socks5_auth
		ui.socks5_saved = false
		ui.focus = ui.socks5_auth ? .Socks5User : .Socks5
	case "TgStt":
		flip(ui, &ui.prefs.stt_enabled)
		if !ui.prefs.stt_enabled {
			stt_stop(ui)
		}
	case "TgTts":
		flip(ui, &ui.prefs.tts_enabled)
		if !ui.prefs.tts_enabled {
			tts_stop(ui)
		}
	case "TtsDownload":
		tts_download(ui)
	case "TtsCancelDownload":
		if ui.tts.download_only {tts_stop(ui)}
	case "TgLaunch":
		when ODIN_OS != .OpenBSD && ODIN_PLATFORM_SUBTARGET != .Android {
			flip(ui, &ui.prefs.launch_at_login)
			apply_autostart(ui.prefs.launch_at_login)
		}
	case "TgTray":
		flip(ui, &ui.prefs.start_in_tray)
		apply_tray(ui)
	case "TgMinTray":
		flip(ui, &ui.prefs.minimize_tray)
		apply_tray(ui)
	case "TgRestore":
		flip(ui, &ui.prefs.restore_last_chat)
	case "TgUpdates":
		when APPIMAGE_UPDATES {
			flip(ui, &ui.prefs.auto_updates)
			appimage_update_set_mode(ui.prefs.auto_updates ? .Automatic : .Manual)
		} else when ODIN_OS == .Darwin {
			macos_update_set_auto(!macos_update_auto())
		}
	case "TgHandDrawn":
		flip(ui, &ui.prefs.hand_drawn_disabled)
		apply_theme(active_theme(ui), ui.accent)
		clear(&anim_cols)
	case "TgThemeFont":
		flip(ui, &ui.prefs.theme_font_disabled)
		apply_theme(active_theme(ui), ui.accent)
		clear(&anim_cols)
	case "TgCentered":
		flip(ui, &ui.prefs.centered_chat)
	case "TgEmojiContacts":
		flip(ui, &ui.prefs.emoji_contacts_only)
		ui.emoji_sets_page = 0
	case "NotifyTest":
		notify_test_start(ui)
	case "TgNotify":
		ui.prefs.notify_desktop = !ui.prefs.notify_desktop
		ui.settings_dirty = true
	case "TgSound":
		if ui.prefs.notify_desktop {
			ui.prefs.notify_sound = !ui.prefs.notify_sound
			ui.settings_dirty = true
		}
	case "TgUiSounds":
		ui.prefs.ui_sounds = !ui.prefs.ui_sounds
		ui.settings_dirty = true
		// Play the thing being turned on, so the toggle answers.
		if ui.prefs.ui_sounds {
			play_sound(.Receive)
		}
	case "TgPreview":
		if ui.prefs.notify_desktop {
			ui.prefs.notify_preview = !ui.prefs.notify_preview
			ui.settings_dirty = true
		}
	case "TgLinkPreviews":
		flip(ui, &ui.prefs.link_previews)
		// Reaction emoji skipped while previews were off may link a
		// public image; let the next timeline load fetch them.
		if ui.prefs.link_previews {
			for code in remote_emoji_missed {delete(code)}
			clear(&remote_emoji_missed)
		}
	case "TgAutoLoadGifs":
		flip(ui, &ui.prefs.auto_load_gifs)
	case "TgMaps":
		flip(ui, &ui.prefs.map_consent)
	case "TgTelemetry":
		set_telemetry(ui, client, !ui.telemetry_enabled)
	case "TgAudit":
		set_audit(ui, client, !ui.audit_enabled)
	case "TgDevMode":
		flip(ui, &ui.prefs.dev_mode)
	case:
		settings_translation_action(ui, id)
	}
}

// Tab and Shift+Tab walk the page's switches, Space or Enter flips the
// focused one. Not while a settings text box has focus, so Space still
// types into it.
@(private)
settings_switch_keys :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if ui.focus == .SettingsSearch && tab_step() != 0 {
		ui.focus = .Compose
		kb_focus = "SettingsSearchBox"
	}
	if ui.settings_section == .Appearance {
		return false // Appearance uses its own order for switches, chips and themes.
	}
	FIELDS :: bit_set[Focus] {
		.Relay,
		.Inbox,
		.Fetch,
		.Client,
		.Socks5,
		.Socks5User,
		.Socks5Password,
		.Gm,
		.KP,
		.EmojiName,
		.EmojiSetsQuery,
		.SettingsSearch,
	}
	if ui.focus in FIELDS {
		return false
	}
	if settings_translation_keys(ui) {return true}
	switch control_keys(settings_check_ids[:settings_check_count]) {
	case .None:
		return false
	case .Moved:
		if kb_focus != "SettingsFolderNew" && !settings_nav_focus(ui, kb_focus) {
			field := nendo.id(kb_focus)
			if ui.settings_section == .Privacy &&
			   strings.has_prefix(kb_focus, "DefaultRetention") {
				reveal_retention_choice("DefaultRetention", field)
			}
			scroll_into_view(nendo.id("SettingsPage"), field)
		}
	case .Pressed:
		settings_flip(ui, client, kb_focus)
	}
	return true
}

@(private)
settings_theme_input :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
) -> (
	handled: bool,
	pressed: string,
) {
	if ui.page != .Settings ||
	   ui.settings_section != .Appearance ||
	   modal_open(ui) ||
	   ui.add_account_open {
		settings_theme_preview_reset(ui)
		return
	}
	if rl.IsKeyPressed(.ESCAPE) || ui.focus == .SettingsSearch {
		settings_theme_preview_reset(ui)
		return rl.IsKeyPressed(.ESCAPE), ""
	}
	pressed = ""
	switch control_keys(theme_control_order[:]) {
	case .Moved:
		settings_theme_preview_reset(ui)
		if settings_nav_focus(ui, kb_focus) {return true, ""}
		field := nendo.id(kb_focus)
		for key, i in theme_tile_keys {
			if key == kb_focus {field = nendo.id("ThemeOpt", u32(i)); break}
		}
		for key, i in THEME_ACCENT_KEYS {
			if key == kb_focus {field = nendo.id("AccentDot", u32(i)); break}
		}
		for control in APPEARANCE_CONTROLS {
			if control.key == kb_focus {field = nendo.id(control.id, control.index); break}
		}
		if kb_focus != "SettingsBack" {scroll_into_view(nendo.id("SettingsPage"), field)}
		return true, ""
	case .Pressed:
		pressed = kb_focus
	case .None:
	}
	if pressed != "" && settings_nav_action(ui, client, pressed) {return true, ""}
	if !ui.settings_gallery {
		for key, i in THEME_ACCENT_KEYS {
			if ui.theme != system_theme_index &&
			   (pressed == key ||
					   (mouse_released() && nendo.pointer_over(nendo.id("AccentDot", u32(i))))) {
				theme_switch(ui, ui.theme, i)
				return true, ""
			}
		}
		return false, pressed
	}
	if pressed == "ThemeToneDark" ||
	   pressed == "ThemeToneLight" ||
	   (mouse_released() && (clicked("ThemeToneDark") || clicked("ThemeToneLight"))) {
		tone: Theme_Tone =
			pressed == "ThemeToneLight" || (mouse_released() && clicked("ThemeToneLight")) ? .Light : .Dark
		settings_theme_preview_reset(ui)
		ui.theme_tone = tone
		return true, ""
	}
	for _, i in theme_packs {
		if !theme_gallery_visible(ui, i) {continue}
		if (mouse_released() && nendo.pointer_over(nendo.id("ThemeOpt", u32(i)))) ||
		   (i < len(theme_tile_keys) && pressed != "" && pressed == theme_tile_keys[i]) {
			settings_theme_preview_reset(ui, .Commit)
			theme_switch(ui, i, ui.accent)
			return true, ""
		}
	}
	if pressed != "" {settings_theme_preview_reset(ui)} else {settings_theme_preview_hover(ui)}
	return false, pressed
}

@(private)
settings_theme_action :: proc(ui: ^Ui_State, pressed: string) -> bool {
	if ui.settings_section != .Appearance || ui.settings_gallery {return false}
	pressed := pressed
	if pressed == "" && mouse_released() {
		for id in ([]string{"ThemeShareBtn", "ThemeEditBtn", "ThemeDeleteBtn"}) {
			if clicked(id) {pressed = id; break}
		}
	}
	switch pressed {
	case "ThemeShareBtn":
		settings_theme_preview_reset(ui)
		if len(ui.chats) == 0 {
			set_status(ui, strings.clone(tr("No chats to share with yet.")), .Info)
			return true
		}
		ui.fwd_open = true
		ui.fwd_kind = .Theme
		clear(&ui.fwd_filter)
		ui.focus = .Fwd
		return true
	case "ThemeEditBtn":
		settings_theme_preview_reset(ui)
		theme_edit_open(ui)
		return true
	case "ThemeDeleteBtn":
		i := active_theme(ui)
		if len(theme_packs) > 0 && theme_packs[i].custom {
			settings_theme_preview_reset(ui)
			confirm_ask(ui, .Delete_Theme, "", theme_packs[i].name, i)
			return true
		}
	}
	return false
}

handle_settings :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !custom_emoji_scanned {
		custom_emoji_scan()
	}

	// Open modals capture everything while open.
	if ui.export_open {
		if len(ui.export_pw) > 0 {ui.export_pw_required = false}
		export_fields(ui)
		if rl.IsKeyPressed(.ESCAPE) {
			close_export(ui)
			return
		}
		// Enter submits the password step.
		if len(ui.export_result) == 0 && rl.IsKeyPressed(.ENTER) {
			do_export(ui, client)
			return
		}
		if !mouse_released() {
			return
		}
		if clicked("ExportGo") && len(ui.export_result) == 0 {
			do_export(ui, client)
			return
		}
		if clicked("ExportSave") && len(ui.export_result) > 0 {
			start_blob_save("nostr-key.ncryptsec", transmute([]u8)ui.export_result)
			return
		}
		if clicked("ExportCopy") && len(ui.export_result) > 0 {
			copy_text(ui, ui.export_result, tr("Encrypted key copied"))
			return
		}
		if clicked("ExportClose") ||
		   clicked("ExportCancel") ||
		   clicked("ExportDone") ||
		   !nendo.pointer_over(nendo.id("ExportModal")) {
			close_export(ui)
		}
		return
	}
	if ui.lang_open {
		if mouse_released() {
			for pair, i in LOCALES {
				if nendo.pointer_over(nendo.id("LangOpt", u32(i))) {
					if ui.prefs.translation_target == "" {translation_clear(ui)}
					delete(ui.prefs.locale)
					ui.prefs.locale = strings.clone(pair[0])
					set_locale(ui.prefs.locale)
					ui.stamp_day = 0 // month names and "Today" change language
					save_settings(ui)
					ui.lang_open = false
					return
				}
			}
			if clicked("LangClose") || !nendo.pointer_over(nendo.id("LangModal")) {
				ui.lang_open = false
			}
		}
		if rl.IsKeyPressed(.ESCAPE) {
			ui.lang_open = false
		}
		return
	}
	if ui.shortcuts_open {
		if rl.IsKeyPressed(.ESCAPE) ||
		   (mouse_released() &&
				   (clicked("ShortClose") || !nendo.pointer_over(nendo.id("ShortModal")))) {
			ui.shortcuts_open = false
		}
		return
	}
	if settings_handle_navigation(ui, client) {return}
	if settings_switch_keys(ui, client) {return}
	theme_handled, theme_pressed := settings_theme_input(ui, client)
	if theme_handled {return}
	if settings_theme_action(ui, theme_pressed) {return}
	if ui.settings_section == .Appearance &&
	   !ui.settings_gallery &&
	   appearance_control_input(ui, theme_pressed) {return}
	if ui.settings_section == .Agents && handle_agents(ui) {return}
	if ui.settings_section == .Devices &&
	   settings_available(ui, .Devices) &&
	   handle_devices(ui, client) {return}

	if !mouse_released() {
		return
	}
	model_press := speech_model_press
	speech_model_press = ""
	// A click that does not arm or fire a danger control disarms whatever
	// was waiting. confirm_touch advances the serial when the arm changes.
	serial := confirm_serial
	defer {
		if serial == confirm_serial {
			keys_disarm(ui)
		}
	}

	for id in settings_check_ids[:settings_check_count] {
		if (id == "TtsDownload" || id == "TtsCancelDownload") && model_press != id {continue}
		if clicked(id) {
			settings_flip(ui, client, id)
			return
		}
	}

	#partial switch ui.settings_section {
	case .Language:
		if handle_settings_translation(ui) {return}
		for i in 0 ..< 2 {
			if nendo.pointer_over(nendo.id("TimeFmt", u32(i))) {
				ui.prefs.hour12 = i == 1
				ui.stamp_day = 0
				save_settings(ui)
				return
			}
		}
		for _, i in DATE_FORMATS {
			if nendo.pointer_over(nendo.id("DateFmt", u32(i))) {
				ui.prefs.date_format = i
				ui.stamp_day = 0
				save_settings(ui)
				return
			}
		}
		if rl.GetTime() < speech_shift_until {return}
		if ui.prefs.stt_enabled {
			for model, i in STT_MODELS {
				if nendo.pointer_over(nendo.id("SttModel", u32(i))) {
					if clicked("SttCancel") {return}
					if !ui.stt.ready[i] {
						if !armed(ui, model.name) {return}
					}
					stt_stop(ui)
					delete(ui.prefs.stt_model)
					ui.prefs.stt_model = strings.clone(model.name)
					save_settings(ui)
					stt_start(ui, purpose = .Download)
					return
				}
			}
		}
		if TTS_AVAILABLE && ui.prefs.tts_enabled {
			for _, i in TTS_VOICES {
				if clicked(fmt.tprintf("TtsPreview%d", i)) {
					ui.prefs.tts_voice = i
					save_settings(ui)
					tts_read(ui, TTS_LANGUAGES[tts_language(ui, "")].preview)
					return
				}
				if nendo.pointer_over(nendo.id("TtsVoice", u32(i))) {
					tts_stop(ui, keep_download = true)
					ui.prefs.tts_voice = i
					save_settings(ui)
					return
				}
			}
		}
	case .Chats:
		if clicked("EmojiSetsBrowse") && ui.emoji_sets_job == nil {
			ui.emoji_sets_open = !ui.emoji_sets_open
			if ui.emoji_sets_open && len(ui.emoji_sets) == 0 && ui.emoji_sets_job == nil {
				ui.emoji_sets_selected = -1
				emoji_sets_job_start(ui, .Browse)
			}
			if !ui.emoji_sets_open && ui.focus == .EmojiSetsQuery {ui.focus = .Compose}
			return
		}
		if ui.emoji_sets_open && ui.emoji_sets_job == nil {
			if clicked("EmojiSetsRefresh") {emoji_sets_job_start(ui, .Browse); return}
			if clicked("EmojiSetsBack") {ui.emoji_sets_selected = -1; ui.focus = .Compose; return}
			if clicked("EmojiSetsPrev") && ui.emoji_sets_page > 0 {ui.emoji_sets_page -= 1; return}
			if clicked("EmojiSetsNext") {ui.emoji_sets_page += 1; return}
			query := strings.to_lower(
				strings.trim_space(string(ui.emoji_sets_query[:])),
				context.temp_allocator,
			)
			for &set, i in ui.emoji_sets {
				if ui.emoji_sets_selected < 0 &&
				   emoji_set_matches(&set, query) &&
				   nendo.pointer_over(nendo.id("EmojiSetRow", u32(i))) {
					ui.emoji_sets_selected = i
					ui.focus = .Compose
					emoji_sets_job_start(ui, .Preview, i)
					return
				}
			}
			index := ui.emoji_sets_selected
			if index >= 0 && index < len(ui.emoji_sets) {
				if clicked("EmojiSetsPreview") {emoji_sets_job_start(ui, .Preview, index); return}
				if ui.emoji_save == nil &&
				   clicked("EmojiSetsImport") {emoji_sets_job_start(ui, .Import, index); return}
				for _, i in ui.emoji_sets[index].items {
					if ui.emoji_save == nil &&
					   nendo.pointer_over(nendo.id("EmojiSetImportItem", u32(i))) {
						emoji_sets_job_start(ui, .Import, index, i)
						return
					}
				}
			}
		}
		for _, i in ui.prefs.quick_reactions {
			if nendo.pointer_over(nendo.id("QuickChip", u32(i))) {
				delete(ui.prefs.quick_reactions[i])
				ordered_remove(&ui.prefs.quick_reactions, i)
				save_settings(ui)
				return
			}
		}
		if clicked("QuickAdd") {
			ui.picker_mode = .Quick_Reaction
			open_picker(ui, "") // focuses and clears the search box
			return
		}
		if clicked("QuickReset") {
			for emoji in ui.prefs.quick_reactions {
				delete(emoji)
			}
			clear(&ui.prefs.quick_reactions)
			for emoji in DEFAULT_QUICK_REACTIONS {
				append(&ui.prefs.quick_reactions, strings.clone(emoji))
			}
			save_settings(ui)
			return
		}
		for name, i in custom_emoji_names {
			if ui.emoji_save == nil &&
			   ui.emoji_sets_job == nil &&
			   nendo.pointer_over(nendo.id("EmojiChip", u32(i))) {
				emoji_remove(ui, name)
				return
			}
		}
		if clicked("EmojiAdd") && ui.emoji_sets_job == nil && ui.emoji_save == nil {
			ui.picking_emoji = true
			rl.OpenFileDialog(true)
			return
		}
		if clicked("EmojiSave") && ui.emoji_sets_job == nil {
			save_staged_emoji(ui)
			return
		}
		if !emoji_save_publishing(ui) && clicked("EmojiCancel") {
			cancel_staged_emoji(ui)
			return
		}
	case .Composer:
		handle_settings_composer(ui)
	case .Connection:
		handle_network(ui, client)
		handle_advanced(ui, client)
	case .Account:
		handle_keys(ui, client)
	case .Privacy:
		handle_storage(ui)
	case .Advanced:
		handle_advanced(ui, client)
	case .Debug:
		handle_debug(ui, client)
	case .KP:
		handle_kp(ui, client)
	}
}

// Focus clicks for the settings text boxes run on press, not release;
// the frame loop calls this before the release-gated handler.
settings_fields :: proc(ui: ^Ui_State) {
	if ui.settings_section == .Account {keys_fields(ui)}
	if ui.settings_section == .Connection {
		if field_mouse(ui, &ui.relay_input, "RelayBox", 14) {
			ui.focus = .Relay
		}
		if field_mouse(ui, &ui.inbox_input, "InboxBox", 14) {
			ui.focus = .Inbox
		}
		if field_mouse(ui, &ui.fetch_input, "FetchBox", 14) {
			ui.focus = .Fetch
		}
		if field_mouse(ui, &ui.client_input, "ClientBox", 14) {
			ui.focus = .Client
		}
		socks5_fields(ui)
	}
	if ui.settings_section == .KP {
		if field_mouse(ui, &ui.kp_input, "KpBox", 14) {
			ui.focus = .KP
		}
	}
	if ui.settings_section == .Chats {
		if ui.emoji_sets_open &&
		   ui.emoji_sets_selected < 0 &&
		   field_mouse(ui, &ui.emoji_sets_query, "EmojiSetsQuery", 14) {
			ui.focus = .EmojiSetsQuery
		}
		if field_mouse(ui, &ui.gm_input, "GmBox", 14) {
			ui.focus = .Gm
		}
		if ui.emoji_save == nil &&
		   len(ui.emoji_staged) > 0 &&
		   field_mouse(ui, &ui.emoji_name, "EmojiNameBox", 14) {
			ui.focus = .EmojiName
		}
	}
	if ui.new_chat_open {return}
	#partial switch ui.focus {
	case .EmojiName:
		if ui.emoji_save == nil {edit_text(ui, &ui.emoji_name)}
	case .Relay, .Inbox, .Fetch, .Client, .Gm, .KP:
		edit_text(ui, active_buf(ui))
	case .Socks5, .Socks5User, .Socks5Password:
		if ui.socks5_job == nil {edit_text(ui, active_buf(ui))}
		if rl.IsKeyPressed(.ENTER) {save_socks5(ui)}
		if rl.IsKeyPressed(.ESCAPE) {ui.focus = .Compose}
	case .EmojiSetsQuery:
		before := avatar_hash(string(ui.emoji_sets_query[:]))
		edit_text(ui, &ui.emoji_sets_query)
		if before != avatar_hash(string(ui.emoji_sets_query[:])) {ui.emoji_sets_page = 0}
	}
	settings_search_field(ui)
	if ui.settings_section == .Chats {
		// Commits every keystroke; the frame loop writes it in the background.
		// Stored trimmed, so a box of only spaces saves as unset.
		if gm := strings.trim_space(string(ui.gm_input[:])); gm != ui.prefs.gm_text {
			delete(ui.prefs.gm_text)
			ui.prefs.gm_text = strings.clone(gm)
			ui.settings_dirty = true
		}
		if len(ui.emoji_staged) > 0 &&
		   ui.focus == .EmojiName &&
		   rl.IsKeyPressed(.ENTER) &&
		   ui.emoji_sets_job == nil {
			save_staged_emoji(ui)
		}
	}
}
