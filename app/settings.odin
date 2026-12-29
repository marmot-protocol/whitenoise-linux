// UI prefs persistence: a tiny JSON blob in XDG config.
package main

import "core:time"

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:thread"

import rl "sdlrl"

// Settings-page knobs. Serialized nested under "prefs".
Prefs :: struct {
	// General
	launch_at_login:       bool,
	auto_updates:          bool, // AppImage checks/downloads; opt-in, macOS uses Sparkle defaults
	tts_enabled:           bool,
	tts_rate:              int,
	tts_auto:              bool,
	tts_chats:             map[string]bool,
	stt_enabled:           bool,
	stt_model:             string,
	tts_voice:             int,
	translation_enabled:   bool, // explicit opt-in; model downloads only on translation
	translation_auto:      bool,
	translation_source:    string, // empty detects the message language locally
	translation_target:    string, // empty follows supported interface locale, otherwise English
	start_in_tray:         bool, // hide after unlock if the tray is available
	minimize_tray:         bool, // hide on close if the tray is available
	restore_last_chat:     bool,
	last_chat:             string, // group id to reopen on launch
	last_account:          string, // account hex chosen last; boot opens on it
	sign_ins_recognized:   map[string]map[string]u64, // account and slot → first seen time
	default_retention:     map[string]u64, // account → founding timer in seconds
	page:                  Page,
	settings_category:     Settings_Section,
	chat_folder:           string,
	hide_when_unfocused:   bool,
	window_w, window_h:    i32, // window points, not renderer pixels
	notes_group:           string, // migrate the old device-local ID when found
	notes_known:           map[string]bool, // account:group IDs found even after rename
	locale:                string, // en/it/de/ja/ko/fi; catalogs applied via i18n.odin
	hour12:                bool,
	date_format:           int, // index into DATE_FORMATS
	quick_reactions:       [dynamic]string,
	emoji_contacts_only:   bool,
	recent_emoji:          [dynamic]string, // emoji picker, newest first, max 8
	recent_searches:       [dynamic]string, // global search, newest first, max 8
	mention_read:          [dynamic]string, // seen mention message ids, capped
	gm_text:               string, // GM button message; "" sends GM_DEFAULT
	gm_sent:               map[string]i64, // group id → local day of its last GM, today's only
	composer:              Composer_Config,
	enter_inserts_newline: bool,
	// Notifications
	notify_desktop:        bool,
	notify_sound:          bool,
	ui_sounds:             bool, // short tones on send, arrival and failure
	notify_preview:        bool,
	// Appearance
	avatar_shape:          Avatar_Shape,
	crop_avatar_shape:     Crop_Shape,
	zoom_pct:              int, // 100 = the default 1.5 render scale
	density:               int, // -1 compact, 0 standard, 1 comfortable
	scroll_speed:          int, // wheel multiplier in percent; 200 = 2x raw
	centered_chat:         bool,
	message_lines:         int, // 0 never collapses message bodies
	reduce_motion:         bool, // snaps every transition; nothing animates
	motion_override:       bool, // false with reduce_motion set is the legacy explicit On
	high_contrast:         bool,
	contrast_override:     bool,
	hand_drawn_disabled:   bool, // only affects packs that opt into drawn material
	theme_font_disabled:   bool, // only affects packs that ship their own typeface
	body_font:             int, // message-body px delta; -2/0/+2 = small/default/large
	emoji_set:             Emoji_Set, // art for the picker, reactions and message emoji
	// Gutters: drag-resized, persisted widths and the collapsed rail.
	rail_w:                int, // chat-list card width
	panel_w:               int, // members/info panel width
	rail_collapsed:        bool, // rail shrinks to the icon nav
	message_pins:          map[string]Message_Pin, // account:chat → local timeline target
	// Chat-list row actions (rowactions.odin). Pins, manual unread
	// reminders and alert choices are local-only; mute is MDK's.
	pinned:                map[string]bool, // sorts above the rest of the rail
	notify_modes:          map[string]Chat_Notify_Mode, // "account:group" → All or Mentions while unmuted
	muted_ids:             map[string]bool, // legacy mutes by group id; read as Nothing until a mode is set
	unread_ids:            map[string]bool, // manual unread reminder
	folders:               [dynamic]string, // user-defined folder names
	folder_of:             map[string]string, // chat id → folder name
	recent_chats:          bool, // false groups the list by folder
	collapsed_folders:     map[string]bool, // folder name; "" is Unfiled
	folder_icons:          map[string]int, // folder name → FOLDER_ICONS index
	folder_colors:         map[string]u32, // folder name → RGB; absent uses the theme accent
	folder_sorts:          map[string]Folder_Sort,
	folder_rules:          map[string]Folder_Rules, // folder name → automatic filing rules
	folder_defaults:       [Folder_Default]string,
	folders_seeded:        bool,
	folder_descriptions:   map[string]string,
	folder_includes:       map[string]map[string]bool,
	folder_excludes:       map[string]map[string]bool,
	// Advanced (telemetry/audit toggles live in marmot's shared
	// sqlite, not here)
	trusted_sites:         [dynamic]string,
	link_previews:         bool, // opt in; the old default-on setting did not record consent
	auto_load_gifs:        bool,
	gif_consent:           bool, // accepted that GIF searches go to GifSnap
	map_consent:           bool, // accepted that shared-location maps load from OpenStreetMap
	map_browser:           Map_Browser, // where "Open in" sends a shared location (geo.odin)
	// Nostr event cards (nevent.odin): where referenced events are
	// pulled from, and the user's own "open in" web client, a URL
	// with {id} standing for the nevent/note token.
	fetch_relays:          [dynamic]string,
	event_client:          string,
	git_client:            Git_Client, // where a git patch card opens; zero is Committish
	socks5_proxy:          string, // numeric IP:port; empty disables; applied on next launch
	socks5_auth:           bool, // credentials live in the encrypted vault, never preferences
	dev_mode:              bool, // shows the Debug / KP inspector sections
	renderer:              rl.Render_Driver, // applied when the window opens; Gpu is the default
	last_backup:           i64, // unix seconds of the last backup written; 0 = never
}

DEFAULT_QUICK_REACTIONS := []string{"👍", "❤️", "😂", "😮", "😢", "🙏"}

// Ceiling on the one-tap row: the message menu strip and the hold fan
// both lay these out on one line.
QUICK_MAX :: 16

default_prefs :: proc() -> Prefs {
	p := Prefs {
		restore_last_chat = true,
		locale            = "en",
		notify_desktop    = true,
		notify_sound      = true,
		ui_sounds         = true,
		notify_preview    = true,
		crop_avatar_shape = .Circle,
		zoom_pct          = 100,
		scroll_speed      = 200,
		message_lines     = DEFAULT_MESSAGE_LINES,
		rail_w            = RAIL_W_DEFAULT,
		panel_w           = PANEL_W_DEFAULT,
		window_w          = 1024,
		window_h          = 700,
	}
	for emoji in DEFAULT_QUICK_REACTIONS {
		append(&p.quick_reactions, strings.clone(emoji))
	}
	for relay in DEFAULT_FETCH_RELAYS {
		append(&p.fetch_relays, strings.clone(relay))
	}
	p.event_client = strings.clone(DEFAULT_EVENT_CLIENT)
	return p
}

Settings :: struct {
	theme:      int,
	theme_name: string, // wins over the int; survives user-theme reordering
	accent:     int,
	nicknames:  map[string]string, // account hex → private local nickname
	drafts:     map[string]string, // group id → unsent composer text
	blocked:    [dynamic]string, // account hexes, local-only
	prefs:      Prefs,
}

when ODIN_TEST {
	@(private)
	settings_test_dir: string
}

settings_path :: proc(allocator := context.temp_allocator, filename := "settings.json") -> string {
	when ODIN_TEST {
		if settings_test_dir != "" {
			return fmt.aprintf(
				"%s/whitenoise/%s",
				settings_test_dir,
				filename,
				allocator = allocator,
			)
		}
	}
	when ODIN_PLATFORM_SUBTARGET == .Android {
		native_cfg := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
		if native_cfg == "" {return ""}
		return fmt.aprintf("%s/whitenoise/%s", native_cfg, filename, allocator = allocator)
	}
	when ODIN_OS == .OpenBSD {
		if sandbox_settings_dir != "" {
			return fmt.aprintf("%s/%s", sandbox_settings_dir, filename, allocator = allocator)
		}
	}
	cfg, err := os.user_config_dir(allocator)
	if err != nil {return ""}
	return fmt.aprintf("%s/%s/%s", cfg, APP_DATA_NAME, filename, allocator = allocator)
}


// "Delete for me" hidden message ids, a JSON array in a sibling file
// so they stay out of settings.json. Local-only, never touches the
// network.
hidden_path :: proc(allocator := context.temp_allocator) -> string {
	path := settings_path(allocator)
	return fmt.aprintf(
		"%s/hidden.json",
		path[:len(path) - len("/settings.json")],
		allocator = allocator,
	)
}

load_hidden :: proc(ui: ^Ui_State) {
	data, read_err := os.read_entire_file(hidden_path(), context.temp_allocator)
	if read_err != nil {
		return
	}
	ids: [dynamic]string
	if json.unmarshal(data, &ids) != nil {
		return
	}
	for id in ids {
		ui.hidden[id] = true // unmarshal allocated the strings; adopt as map keys
	}
	delete(ids)
}

save_hidden :: proc(ui: ^Ui_State) {
	path := hidden_path()
	os.make_directory(path[:len(path) - len("/hidden.json")])

	ids := make([dynamic]string, context.temp_allocator)
	for id in ui.hidden {
		append(&ids, id)
	}
	data, err := json.marshal(ids[:], allocator = context.temp_allocator)
	if err != nil {
		return
	}
	_ = os.write_entire_file(path, data)
}

Settings_Load :: enum {
	Preferences,
	Session,
}

load_settings :: proc(ui: ^Ui_State, mode: Settings_Load = .Session) {
	sign_in_reviews_free(ui.prefs.sign_ins_recognized)
	retention_defaults_free(ui.prefs.default_retention)
	delete(ui.prefs.notes_group)
	for id in ui.prefs.notes_known {delete(id)}
	delete(ui.prefs.notes_known)
	ui.prefs = default_prefs()
	legacy_filter: int
	migrate_folders := false
	defer {
		if migrate_folders && !ui.prefs.folders_seeded {
			folder_restore_defaults(ui)
			kind := Folder_Default.Chats
			switch legacy_filter {
			case 1:
				kind = .Unread
			case 2:
				kind = .Groups
			case 3:
				if ui.prefs.page == .Chats {
					ui.page, ui.prefs.page = .Archived, .Archived
				}
			case:
			}
			delete(ui.prefs.chat_folder)
			ui.prefs.chat_folder = ""
			if ui.prefs.recent_chats || kind != .Chats {
				ui.prefs.chat_folder = strings.clone(ui.prefs.folder_defaults[kind])
			}
			ui.settings_dirty = true
		}
		ui.chat_folder = ""
		for name in ui.prefs.folders {
			if name == ui.prefs.chat_folder {ui.chat_folder = name; break}
		}
		if len(ui.prefs.recent_emoji) == 0 {
			for emoji in QUICK_REACT {
				append(&ui.prefs.recent_emoji, strings.clone(emoji))
			}
		}
	}
	if mode == .Session {load_hidden(ui)}

	path := settings_path()
	data, read_err := os.read_entire_file(path, context.temp_allocator)
	defer mem.zero_slice(data)
	if read_err != nil {
		ui.prefs.recent_chats = true
		if path != "" && read_err == .Not_Exist {
			migrate_folders = true
		} else {
			fmt.eprintfln("settings: couldn't read settings.json: %v", read_err)
		}
		return
	}
	// Decode folder rules separately so one bad tree cannot reset other preferences.
	wire: struct {
		using _:    Settings,
		prefs_wire: struct {
			using _:        Prefs,
			ignore_folders: struct{} `json:"folder_rules"`,
			chat_filter:    json.Value,
			remote_gifs:    json.Value `json:"auto_load_gifs"`,
		} `json:"prefs"`,
	}
	wire.prefs_wire.message_lines = DEFAULT_MESSAGE_LINES
	decode := json.unmarshal(data, &wire)
	defer json.destroy_value(wire.prefs_wire.chat_filter)
	defer json.destroy_value(wire.prefs_wire.remote_gifs)
	settings: Settings = wire
	settings.prefs = wire.prefs_wire
	defer sign_in_reviews_free(settings.prefs.sign_ins_recognized)
	defer retention_defaults_free(settings.prefs.default_retention)
	defer {
		delete(settings.prefs.notes_group)
		for id in settings.prefs.notes_known {delete(id)}
		delete(settings.prefs.notes_known)
	}
	if decode != nil {
		settings_discard_private(settings.nicknames, settings.drafts, settings.blocked)
		if err, unsupported := decode.(json.Unsupported_Type_Error); unsupported {
			fmt.eprintfln(
				"settings: couldn't decode settings.json: unsupported %v at line %d",
				err.token.kind,
				err.token.pos.line,
			)
		} else {
			fmt.eprintfln("settings: couldn't decode settings.json: %v", decode)
		}
		return
	}
	migrate_folders = true
	ui.theme = clamp(settings.theme, 0, max(len(theme_packs) - 1, 0))
	// The name wins when it still resolves: a user theme's index moves
	// when files come and go, the name doesn't.
	for pack, i in theme_packs {
		if pack.name == settings.theme_name {
			ui.theme = i
			break
		}
	}
	delete(settings.theme_name)
	ui.accent = clamp(settings.accent, 0, 4)
	if mode == .Session {
		ui.nicknames = settings.nicknames // unmarshal allocated on the heap; adopt as-is
		ui.drafts = settings.drafts
		for hex in settings.blocked {ui.blocked[hex] = true}
		delete(settings.blocked)
	} else {
		settings_discard_private(settings.nicknames, settings.drafts, settings.blocked)
	}

	// zoom_pct 0 marks a pre-prefs settings.json (or a fresh one):
	// keep the defaults instead of adopting a zeroed struct.
	if settings.prefs.zoom_pct != 0 {
		#partial switch value in wire.prefs_wire.chat_filter {
		case json.Integer:
			if value >= 1 && value <= 3 {legacy_filter = int(value)}
		case json.String:
			switch value {
			case "Unread":
				legacy_filter = 1
			case "Groups":
				legacy_filter = 2
			}
		}
		for relay in ui.prefs.fetch_relays {delete(relay)}
		delete(ui.prefs.quick_reactions)
		delete(ui.prefs.fetch_relays)
		ui.prefs = settings.prefs
		// Inherit the old behavior only if the separate choice was never saved.
		ui.prefs.auto_load_gifs =
			wire.prefs_wire.remote_gifs.(json.Boolean) or_else ui.prefs.link_previews
		settings_read_folder_rules(ui, data)
		settings.prefs.sign_ins_recognized = nil
		settings.prefs.default_retention = nil
		settings.prefs.notes_group = ""
		settings.prefs.notes_known = nil
		if ui.prefs.settings_category == .Home {
			ui.prefs.settings_category = migrate_legacy_settings_category(data, ui.prefs.dev_mode)
		}
	}
	if ui.prefs.composer.order[0] != .None && !composer_config_load(&ui.prefs.composer) {
		ui.prefs.composer = {}
	}
	if ui.prefs.density < -1 || ui.prefs.density > 1 {ui.prefs.density = 0}
	ui.prefs.message_lines = max(ui.prefs.message_lines, 0)
	if ui.prefs.window_w <= 0 {ui.prefs.window_w = 1024}
	if ui.prefs.window_h <= 0 {ui.prefs.window_h = 700}
	if int(ui.prefs.page) < 0 || ui.prefs.page > max(Page) {ui.prefs.page = .Chats}
	if category := ui.prefs.settings_category;
	   int(category) < 0 || category > max(Settings_Section) {
		ui.prefs.settings_category = .Home
	} else {
		ui.prefs.settings_category = settings_category(category)
	}
	ui.page = ui.prefs.page
	ui.settings_section = ui.prefs.settings_category
	// Fields added after prefs shipped: 0 means an older settings.json.
	if ui.prefs.scroll_speed == 0 {
		ui.prefs.scroll_speed = 200
	}
	if ui.prefs.rail_w == 0 {
		ui.prefs.rail_w = RAIL_W_DEFAULT
	}
	if ui.prefs.panel_w == 0 {
		ui.prefs.panel_w = PANEL_W_DEFAULT
	}
	ui.prefs.avatar_shape = Avatar_Shape(
		clamp(int(ui.prefs.avatar_shape), 0, int(Avatar_Shape.Square)),
	)
	ui.prefs.crop_avatar_shape = normalized_crop_shape(ui.prefs.crop_avatar_shape)
	ui.prefs.emoji_set = Emoji_Set(clamp(int(ui.prefs.emoji_set), 0, int(max(Emoji_Set))))
	ui.prefs.map_browser = Map_Browser(clamp(int(ui.prefs.map_browser), 0, int(max(Map_Browser))))
	ui.prefs.git_client = Git_Client(clamp(int(ui.prefs.git_client), 0, int(max(Git_Client))))
	ui.prefs.renderer = rl.Render_Driver(
		clamp(int(ui.prefs.renderer), 0, int(max(rl.Render_Driver))),
	)
	// ponytail: an empty list reads as "older settings.json", so the
	// defaults come back; a user who wants no fetch relays at all
	// cannot have that yet.
	if len(ui.prefs.fetch_relays) == 0 {
		for relay in DEFAULT_FETCH_RELAYS {
			append(&ui.prefs.fetch_relays, strings.clone(relay))
		}
	}
	if len(ui.prefs.event_client) == 0 {
		ui.prefs.event_client = strings.clone(DEFAULT_EVENT_CLIENT)
	}
}

// load_settings already checked the syntax. Walk tokens so a duplicate
// key invalidates only the folder parsed from that slice.
@(private = "file")
settings_skip_json :: proc(p: ^json.Parser) -> bool {
	depth := 0
	for {
		#partial switch p.curr_token.kind {
		case .Open_Brace, .Open_Bracket:
			depth += 1
		case .Close_Brace, .Close_Bracket:
			depth -= 1
		case .EOF:
			return false
		}
		if _, err := json.advance_token(p); err != nil {return false}
		if depth <= 0 {return depth == 0}
	}
}

@(private = "file")
settings_enter_json :: proc(p: ^json.Parser, key: string) -> bool {
	for p.curr_token.kind != .Close_Brace {
		name, err := json.parse_object_key(p, p.allocator)
		if err != nil || json.parse_colon(p) != nil {return false}
		if name == key {return json.allow_token(p, .Open_Brace)}
		if !settings_skip_json(p) || json.parse_comma(p) {return false}
	}
	return false
}

@(private = "file")
settings_read_folder_rules :: proc(ui: ^Ui_State, data: []byte) {
	p := json.make_parser(data, allocator = context.temp_allocator)
	if !json.allow_token(&p, .Open_Brace) ||
	   !settings_enter_json(&p, "prefs") ||
	   !settings_enter_json(&p, "folder_rules") {
		return
	}
	for p.curr_token.kind != .Close_Brace {
		name, err := json.parse_object_key(&p, p.allocator)
		if err != nil || json.parse_colon(&p) != nil {return}
		start := p.curr_token.pos.offset
		if !settings_skip_json(&p) {return}
		encoded := data[start:p.curr_token.pos.offset]
		value, parse_err := json.parse(encoded, parse_integers = true, allocator = p.allocator)
		set: Folder_Rules
		if parse_err == nil &&
		   json.unmarshal(encoded, &set) == nil &&
		   folder_rules_valid(set, value) {
			folder_rules_store(ui, name, set)
		} else {
			folder_rules_free(set)
		}
		if json.parse_comma(&p) {break}
	}
}

@(private = "file")
migrate_legacy_settings_category :: proc(data: []byte, dev_mode: bool) -> Settings_Section {
	// Legacy IDs are independent of the current Settings_Section order.
	legacy: struct {
		prefs: struct {
			settings_category:                              Maybe(Settings_Section),
			settings_section, settings_tab, settings_level: int,
		},
	}
	if json.unmarshal(data, &legacy, allocator = context.temp_allocator) != nil ||
	   legacy.prefs.settings_category != nil {return .Home}
	switch legacy.prefs.settings_section {
	case 1:
		switch legacy.prefs.settings_tab {
		case 1:
			return .Language
		case 2, 3:
			return .Chats
		case:
			return .Advanced
		}
	case 2:
		return .Chats
	case 3:
		return .Language
	case 4:
		return .Connection
	case 5, 14:
		return .Account
	case 6:
		return .Appearance
	case 7:
		return .Notifications
	case 8:
		return .Privacy
	case 9:
		if legacy.prefs.settings_level == 1 && legacy.prefs.settings_tab == 0 {return .Privacy}
		return .Advanced
	case 10:
		return .Help
	case 11, 12:
		return dev_mode ? .Advanced : .Home
	case 13:
		return .Advanced
	case:
		return .Home
	}
}

@(private)
sign_in_reviews_drop :: proc(prefs: ^Prefs, account: string) {
	key, slots := delete_key(&prefs.sign_ins_recognized, account)
	sign_in_review_slots_free(slots)
	delete(key)
}

@(private = "file")
sign_in_reviews_free :: proc(accounts: map[string]map[string]u64) {
	for account, slots in accounts {
		sign_in_review_slots_free(slots)
		delete(account)
	}
	delete(accounts)
}

@(private = "file")
sign_in_review_slots_free :: proc(slots: map[string]u64) {
	for slot in slots {delete(slot)}
	delete(slots)
}

@(private = "file")
retention_defaults_free :: proc(defaults: map[string]u64) {
	for account in defaults {delete(account)}
	delete(defaults)
}

// Unlock restores only session-local data. The already loaded preferences
// (including emoji history) keep their original ownership across relocks.
load_session_settings :: proc(ui: ^Ui_State) {
	load_hidden(ui)
	data, read_err := os.read_entire_file(settings_path(), context.temp_allocator)
	defer mem.zero_slice(data)
	if read_err != nil {return}
	settings: struct {
		nicknames: map[string]string,
		drafts:    map[string]string,
		blocked:   [dynamic]string,
	}
	if json.unmarshal(data, &settings) != nil {
		settings_discard_private(settings.nicknames, settings.drafts, settings.blocked)
		return
	}
	ui.nicknames, ui.drafts = settings.nicknames, settings.drafts
	for hex in settings.blocked {ui.blocked[hex] = true}
	delete(settings.blocked)
}

settings_discard_private :: proc(nicknames, drafts: map[string]string, blocked: [dynamic]string) {
	for entries in ([2]map[string]string{nicknames, drafts}) {
		for key, text in entries {
			mem.zero_slice(transmute([]u8)key)
			mem.zero_slice(transmute([]u8)text)
			delete(key); delete(text)
		}
		delete(entries)
	}
	for hex in blocked {mem.zero_slice(transmute([]u8)hex); delete(hex)}
	delete(blocked)
}

save_settings :: proc(ui: ^Ui_State, background := false) {
	timing_start := time.tick_now()
	defer local_timing_end(.settings_save, timing_start)
	remember_workspace(ui)
	ui.prefs.crop_avatar_shape = normalized_crop_shape(ui.prefs.crop_avatar_shape)
	ui.settings_dirty = false

	blocked := make([dynamic]string, context.temp_allocator)
	for hex in ui.blocked {
		append(&blocked, hex)
	}
	data, err := json.marshal(
		Settings {
			theme = ui.theme,
			theme_name = len(theme_packs) > 0 ? theme_packs[clamp(ui.theme, 0, len(theme_packs) - 1)].name : "",
			accent = ui.accent,
			nicknames = ui.nicknames,
			drafts = ui.drafts,
			blocked = blocked,
			prefs = ui.prefs,
		},
		allocator = context.allocator,
	)
	if err != nil {
		return
	}
	if !background && ui.settings_job == nil {
		defer {mem.zero_slice(data); delete(data)}
		path := settings_path()
		if path == "" {return}
		os.make_directory(path[:len(path) - len("/settings.json")])
		_ = os.write_entire_file(path, data)
		return
	}
	mem.zero_slice(ui.settings_pending)
	delete(ui.settings_pending)
	ui.settings_pending = data
	settings_drain(ui)
}

@(private)
Settings_Work :: struct {
	worker: ^thread.Thread,
	data:   []u8,
}

// Snapshot at frame end so every navigation path uses the same writer.
@(private)
remember_workspace :: proc(ui: ^Ui_State) {
	category := settings_category(ui.settings_section)
	if category == .Home {category = ui.prefs.settings_category}
	if ui.prefs.page == ui.page &&
	   ui.prefs.settings_category == category &&
	   ui.prefs.chat_folder == ui.chat_folder {return}
	ui.prefs.page = ui.page
	ui.prefs.settings_category = category
	if ui.prefs.chat_folder != ui.chat_folder {
		delete(ui.prefs.chat_folder)
		ui.prefs.chat_folder = strings.clone(ui.chat_folder)
	}
	ui.settings_dirty = true
}

// A single writer preserves call order across chat switches and other prefs.
// It owns serialized bytes, never aliases mutable Ui_State maps or strings.
@(private)
settings_drain :: proc(ui: ^Ui_State) {
	job := ui.settings_job
	if job != nil {
		if !thread.is_done(job.worker) {return}
		thread.join(job.worker)
		thread.destroy(job.worker)
		mem.zero_slice(job.data)
		delete(job.data)
		free(job)
		ui.settings_job = nil
	}
	if len(ui.settings_pending) == 0 {return}
	job = new(Settings_Work)
	job.data, ui.settings_pending = ui.settings_pending, nil
	job.worker = thread.create(proc(t: ^thread.Thread) {
		context.allocator = reload_allocator()
		job := (^Settings_Work)(t.data)
		path := settings_path()
		if path != "" {
			os.make_directory(path[:len(path) - len("/settings.json")])
			_ = os.write_entire_file(path, job.data)
		}
		frame_wake()
	})
	job.worker.data = job
	ui.settings_job = job
	thread.start(job.worker)
}

@(private)
settings_stop :: proc(ui: ^Ui_State) {
	if ui.settings_dirty {save_settings(ui)}
	for ui.settings_job != nil {
		thread.join(ui.settings_job.worker)
		settings_drain(ui)
	}
}
