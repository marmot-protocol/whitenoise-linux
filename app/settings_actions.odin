package main

import "core:fmt"
import "core:strings"
import sdl "vendor:sdl3"

_ :: sdl

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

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
	case "SettingsDonate":
		settings_open(ui, client, .Donate, jump = .Keep_Search)
	case "DonateOpen":
		open_link(ui, DONATE_URL)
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
