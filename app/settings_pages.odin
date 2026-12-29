// Settings Control Panel and compact, immediately applied property pages.
package main

import "core:fmt"
import "core:strings"
import "core:sync"

import "nendo"
import rl "sdlrl"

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
	Donate,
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
	.Donate        = N_("Donate"),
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
	width: f32
	if g_ui != nil {
		group := settings_box()
		width = settings_body_width(g_ui) - f32(group.padding.left + group.padding.right)
	}
	scene := prepare_navigation(
		{id, title, detail},
		active_navigation,
		nendo.pointer_over(nendo.id(id)),
		kb_focus == id,
		settings_tap_size(0),
		width,
	)
	present_navigation(scene)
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
						case .Donate:
							settings_donate()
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
