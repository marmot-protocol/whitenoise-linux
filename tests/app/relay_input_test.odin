package main

import marmot "../marmot"
import "base:runtime"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:text/edit"
import "nendo"
import rl "sdlrl"

// SDL and nendo own process globals, so run this in its own process.
@(test)
relay_input_dispatch :: proc(t: ^testing.T) {
	if !test_isolated() {return}
	context.allocator = runtime.default_context().allocator
	rl.InitWindow(1024, 900, "Relay input")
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
	init_layout(&memory, 32768, {1024, 900})
	defer {nendo.set_context(previous); delete(memory)}
	ui := Ui_State {
		page                    = .Settings,
		settings_section        = .Connection,
		settings_anchor         = "AddRelayRow",
		settings_scroll_pending = true,
		account_ref             = "offline-relay-fixture",
		selected                = -1,
		selected_contact        = -1,
		row_menu                = -1,
		member_menu             = -1,
		member_nick             = -1,
		audit_scanned           = true,
	}
	edit.init(&ui.ed, context.allocator, context.allocator)
	ui.prefs = default_prefs()
	ui.prefs.reduce_motion = true
	append(
		&ui.accounts,
		Account_Row_Ui{id_hex = ui.account_ref, name = "Offline fixture", local = true},
	)
	append(&ui.profile.nip65, "wss://outbox.example")
	append(&ui.profile.inbox, "wss://inbox.example")
	g_ui, g_prefs = &ui, &ui.prefs
	defer {g_ui, g_prefs = nil, nil; forced_release, text_field_live = false, false}
	custom_emoji_scanned = true
	client_dir, client_err := os.make_directory_temp("", "wn-relay-policy", context.temp_allocator)
	if !testing.expect(t, client_err == nil) {return}
	defer os.remove_all(client_dir)
	sync.lock(&test_home_lock)
	defer sync.unlock(&test_home_lock)
	previous_home := data_home
	data_home = client_dir
	defer {vault_lock(); data_home = previous_home}
	if !testing.expect_value(t, vault_create("disposable-test-password"), Vault_Err.None) {return}
	client := test_client_open(t, client_dir)
	if client == nil {return}
	defer marmot.client_free(client)
	previous_jobs := account_jobs
	account_jobs = nil
	busy := Account_Job {
		account = ui.account_ref,
	}
	append(&account_jobs, &busy)
	defer {delete(account_jobs); account_jobs = previous_jobs}
	frame :: proc(ui: ^Ui_State) -> []nendo.Render_Command {
		nendo.set_pointer({-100, -100}, .Up)
		anim_tick(1.0 / 60)
		banner_tick(ui)
		commands := build_layout(ui, 0)
		if settings_resolve_scroll(ui) {commands = build_layout(ui, 0)}
		return commands
	}
	click :: proc(t: ^testing.T, ui: ^Ui_State, client: ^marmot.Client, id: string) -> bool {
		data := nendo.element(nendo.id(id))
		if !testing.expect(t, data.found, id) {return false}
		b := data.rect
		nendo.set_pointer({b.x + b.width / 2, b.y + b.height / 2}, .Up)
		if !testing.expect(t, nendo.pointer_over(nendo.id(id)), id) {return false}
		forced_release = true
		handle_settings(ui, client)
		forced_release = false
		return true
	}
	if !testing.expect(t, os.set_env("WN_SOCKS5_PROXY", "") == nil) {return}
	for _ in 0 ..< 3 {frame(&ui)}
	box := nendo.element(nendo.id("RelayBox"))
	if !testing.expect(t, box.found) {return}
	nendo.set_pointer({box.rect.x + box.rect.width / 2, box.rect.y + box.rect.height / 2}, .Down)
	rl.PushMouseButton(.LEFT, true)
	rl.PushChar('r')
	settings_fields(&ui)
	rl.PushMouseButton(.LEFT, false)
	testing.expect_value(t, string(ui.relay_input[:]), "r")
	testing.expect_value(t, string(ui.settings_search[:]), "")
	text_drag = nil

	for inbox in ([]bool{false, true}) {
		field := inbox ? &ui.inbox_input : &ui.relay_input
		button := inbox ? "AddInboxBtn" : "AddRelayBtn"
		focus := inbox ? Focus.Inbox : Focus.Relay
		relay := inbox ? "wss://inbox.example" : "wss://outbox.example"
		ui.settings_anchor = inbox ? "AddInboxRow" : "AddRelayRow"
		ui.settings_scroll_pending = true
		for input in ([]string{relay, strings.concatenate({" \t", relay, "\u3000"}, context.temp_allocator)}) {
			ed_set(&ui, field, input)
			ui.focus = .Compose
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			for _ in 0 ..< 3 {frame(&ui)}
			if !click(t, &ui, client, button) {return}
			commands := frame(&ui)
			error := ui.client_status
			testing.expect_value(t, ui.client_status_kind, Status_Kind.Info)
			testing.expect_value(t, ui.focus, focus)
			testing.expect_value(t, string(field[:]), input)
			testing.expect_value(t, len(account_jobs), 1)
			testing.expect(t, account_jobs[0] == &busy)
			testing.expect_value(t, ui.profile.nip65[0], "wss://outbox.example")
			testing.expect_value(t, ui.profile.inbox[0], "wss://inbox.example")
			visible := false
			for command in commands {
				if command.kind != .Text {continue}
				text := command.text.text
				visible ||= text == error
			}
			testing.expect(t, visible, "duplicate feedback is rendered on the next frame")
		}
		// Other-list membership and distinct endpoint spellings remain eligible.
		for input in ([]string{inbox ? "wss://outbox.example" : "wss://inbox.example", "wss://new.example/archive.onion", strings.concatenate({relay, "/"}, context.temp_allocator), "WSS://OUTBOX.EXAMPLE"}) {
			ed_set(&ui, field, input)
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			frame(&ui)
			if !click(t, &ui, client, button) {return}
			testing.expect_value(t, ui.client_status_kind, Status_Kind.Info)
			testing.expect_value(t, string(field[:]), input)
			testing.expect_value(t, len(account_jobs), 1)
		}
	}
	for kind in 0 ..< 3 {
		fields := [3]^[dynamic]u8{&ui.relay_input, &ui.inbox_input, &ui.fetch_input}
		buttons := [3]string{"AddRelayBtn", "AddInboxBtn", "AddFetchBtn"}
		anchors := [3]string{"AddRelayRow", "AddInboxRow", "AddFetchRow"}
		focuses := [3]Focus{.Relay, .Inbox, .Fetch}
		field := fields[kind]
		ui.settings_anchor = anchors[kind]
		ui.settings_scroll_pending = true
		fetch_count := len(ui.prefs.fetch_relays)
		for input in ([]string{"", " \t\u3000"}) {
			ed_set(&ui, field, input)
			ui.focus = .Compose
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			for _ in 0 ..< 3 {frame(&ui)}
			if !click(t, &ui, client, buttons[kind]) {return}
			commands := frame(&ui)
			error := ui.client_status
			testing.expect(t, error != "", "empty relay input provides feedback")
			testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)
			testing.expect_value(t, ui.focus, focuses[kind])
			testing.expect_value(t, string(field[:]), input)
			testing.expect_value(t, len(account_jobs), 1)
			testing.expect_value(t, len(ui.profile.nip65), 1)
			testing.expect_value(t, len(ui.profile.inbox), 1)
			testing.expect_value(t, len(ui.prefs.fetch_relays), fetch_count)
			visible := false
			for command in commands {
				if command.kind != .Text {continue}
				text := command.text.text
				visible ||= text == error
			}
			testing.expect(t, visible, "empty relay feedback is rendered on the next frame")
		}
	}
	home, err := os.make_directory_temp("", "wn-fetch-relay", context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	defer os.remove_all(home)
	previous_config := os.get_env("XDG_CONFIG_HOME", context.temp_allocator)
	os.set_env("XDG_CONFIG_HOME", home)
	defer {
		settings_stop(&ui)
		if previous_config ==
		   "" {os.unset_env("XDG_CONFIG_HOME")} else {os.set_env("XDG_CONFIG_HOME", previous_config)}
	}
	ui.settings_anchor = "AddFetchRow"
	ui.settings_scroll_pending = true
	initial := len(ui.prefs.fetch_relays)
	for input in ([]string{"not-a-url", "https://relay.example", "wss://", "ws:///path", "wss://relay.example:bad", "wss://relay.example:65536", "wss://[not-ipv6]", "wss://relay.example/a b", "wss://<relay>", "wss://relay\".example", "wss://%", "wss://%zz", "wss://%20", "wss://user@@relay.example"}) {
		ed_set(&ui, &ui.fetch_input, input)
		ui.focus = .Compose
		for _ in 0 ..< 3 {frame(&ui)}
		if !click(t, &ui, nil, "AddFetchBtn") {return}
		commands := frame(&ui)
		testing.expect_value(t, len(ui.prefs.fetch_relays), initial)
		testing.expect_value(t, string(ui.fetch_input[:]), input)
		testing.expect_value(t, ui.focus, Focus.Fetch)
		testing.expect_value(t, ui.client_status_kind, Status_Kind.Error)
		visible := false
		for command in commands {
			if command.kind != .Text {continue}
			text := command.text.text
			visible ||= text == ui.client_status
		}
		testing.expect(t, visible, "invalid URL feedback is rendered on the next frame")
		testing.expect(t, !os.exists(settings_path()), "rejected input is not saved")
	}
	for input, i in ([]string{"wss://relay.example/hidden.onion", "ws://localhost:8080/relay?token=abc", "ws://127.0.0.1:9000", "wss://[::1]:443/path?x=1", "  wss://relay.example/path  ", "wss://user.onion:pass@relay.example/a%20b?token=%40", "wss://r%65lay.example", "WSS://Relay.Example/Path?Token=A", "Ws://localhost:8080", "wss://%FF.onion/"}) {
		ui.client_status, ui.banner, ui.banner_seen = "", "", ""
		ed_set(&ui, &ui.fetch_input, input)
		frame(&ui)
		if !click(t, &ui, client, "AddFetchBtn") {return}
		testing.expect_value(t, ui.client_status, "")
		testing.expect_value(t, len(ui.prefs.fetch_relays), initial + i + 1)
		expected := strings.trim_space(input)
		switch input {
		case "WSS://Relay.Example/Path?Token=A":
			expected = "wss://Relay.Example/Path?Token=A"
		case "Ws://localhost:8080":
			expected = "ws://localhost:8080"
		}
		testing.expect_value(t, ui.prefs.fetch_relays[initial + i], expected)
		testing.expect_value(t, len(ui.fetch_input), 0)
		testing.expect(t, os.exists(settings_path()))
	}

	text_visible :: proc(commands: []nendo.Render_Command, expected: string) -> bool {
		for command in commands {
			if command.kind == .Text && strings.contains(command.text.text, expected) {return true}
		}
		return false
	}
	endpoint :: "127.0.0.1:9050"
	if !testing.expect(t, os.set_env("WN_SOCKS5_PROXY", endpoint) == nil) {return}
	ui.prefs.socks5_proxy = endpoint
	for add in ([]struct {
			field:          ^[dynamic]u8,
			button, anchor: string,
		}{{&ui.relay_input, "AddRelayBtn", "AddRelayRow"}, {&ui.inbox_input, "AddInboxBtn", "AddInboxRow"}}) {
		ui.settings_anchor = add.anchor
		ui.settings_scroll_pending = true
		for attempt in ([][2]string{{"WSS://relay.ONION.:443/ws", "Onion relays aren't supported"}, {"wss://relay。onion:443/ws", "Onion relays aren't supported"}, {"wss://relay.onion:bad", "Enter a valid address"}, {"wss://%FF.onion/", "Enter a valid address"}}) {
			ed_set(&ui, add.field, attempt[0])
			ui.focus = .Compose
			ui.client_status, ui.banner, ui.banner_seen = "", "", ""
			frame(&ui)
			if !click(t, &ui, client, add.button) {return}
			testing.expect(t, text_visible(frame(&ui), attempt[1]), attempt[0])
			testing.expect_value(t, string(add.field[:]), attempt[0])
		}
	}
	ui.settings_anchor = "AddFetchRow"
	ui.settings_scroll_pending = true
	fetch_count := len(ui.prefs.fetch_relays)
	for proxy, i in ([]struct {
			active, saved, feedback, url: string,
		}{{"", "", "no active SOCKS5 proxy", "ws://user:pass@relay%2Eonion:9000/ws"}, {"", endpoint, "saved SOCKS5 proxy isn't active", "wss://relay。onion:443/ws"}, {endpoint, "127.0.0.1:9150", "saved SOCKS5 changes won't apply", "wss://relay.ONION.:443/ws"}, {endpoint, endpoint, "Saved changes take effect after you restart", "wss://relay.onion/ws"}}) {
		if !testing.expect(t, os.set_env("WN_SOCKS5_PROXY", proxy.active) == nil) {return}
		ui.prefs.socks5_proxy = proxy.saved
		ui.client_status, ui.banner, ui.banner_seen = "", "", ""
		ed_set(&ui, &ui.fetch_input, proxy.url)
		frame(&ui)
		if !click(t, &ui, client, "AddFetchBtn") {return}
		if !testing.expect_value(t, len(ui.prefs.fetch_relays), fetch_count + i + 1) {return}
		testing.expect_value(t, ui.prefs.fetch_relays[fetch_count + i], proxy.url)
		testing.expect_value(t, len(ui.fetch_input), 0)
		frame(&ui)
		testing.expect(t, strings.contains(ui.toast, proxy.feedback), proxy.feedback)
		testing.expect(t, nendo.element(nendo.id("Toast")).found, "relay advisory is visible")
	}
	ui.settings_anchor = "NetworkFetchGroup"
	for len(ui.prefs.fetch_relays) > 0 {
		remaining := len(ui.prefs.fetch_relays) - 1
		ui.settings_scroll_pending = true
		frame(&ui)
		data := nendo.element(nendo.id("FetchRemove", 0))
		if !testing.expect(t, data.found) {return}
		nendo.set_pointer(
			{data.rect.x + data.rect.width / 2, data.rect.y + data.rect.height / 2},
			.Up,
		)
		forced_release = true
		handle_settings(&ui, client)
		forced_release = false
		if !testing.expect_value(t, len(ui.prefs.fetch_relays), remaining) {return}
	}
	testing.expect(
		t,
		text_visible(frame(&ui), "No event fetch relays."),
		"empty list is explained",
	)
	settings_stop(&ui)
	reopened: Ui_State
	load_settings(&reopened, .Preferences)
	testing.expect_value(t, len(reopened.prefs.fetch_relays), 0)
}
