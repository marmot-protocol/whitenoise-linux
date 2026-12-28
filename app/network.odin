// Connection settings: relay health, published and event-fetch relay lists,
// SOCKS5, and link preferences.
package main

import "core:encoding/json"
import "core:fmt"
import "core:hash"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:unicode"
import "core:unicode/utf8"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

// Health is polled on the frame loop, not pushed by marmot.
HEALTH_REFRESH_SECS :: 5.0

@(private = "file")
health_last: f64 = -1

@(private)
Health_Job :: struct {
	worker:   ^thread.Thread,
	client:   ^marmot.Client,
	revision: u64,
	result:   marmot.Relay_Health,
	ok:       bool,
	done:     bool,
}
@(private)
health_job: ^Health_Job
@(private = "file")
health_revision: u64
@(private = "file")
health_wanted: bool
@(private)
health_checking: bool

@(private = "file")
socks5_previous: [2]u64
@(private = "file")
socks5_saved_auth: u64
@(private = "file")
socks5_edited: [2]bool
@(private = "file")
socks5_attempted: bool
@(private = "file")
relay_error_focus: Focus
@(private = "file")
relay_error_hash: u64

@(private = "file")
socks5_hashes :: proc(ui: ^Ui_State) -> [2]u64 {
	// Credentials reject NUL, so a separator preserves the field boundary.
	separator := [1]u8{0}
	user := hash.fnv64a(separator[:], hash.fnv64a(ui.socks5_username[:]))
	return {hash.fnv64a(ui.socks5_input[:]), hash.fnv64a(ui.socks5_password[:], user)}
}

@(private = "file")
socks5_changed :: proc(ui: ^Ui_State) -> bool {
	if ui.socks5_enabled != (ui.prefs.socks5_proxy != "") {return true}
	if !ui.socks5_enabled {return false}
	return(
		string(ui.socks5_input[:]) != ui.prefs.socks5_proxy ||
		ui.socks5_auth != ui.prefs.socks5_auth ||
		(ui.socks5_auth && socks5_hashes(ui)[1] != socks5_saved_auth) \
	)
}

@(private)
settings_account_busy :: proc(ui: ^Ui_State) -> bool {
	for job in account_jobs {
		if job.account == ui.account_ref {return true}
	}
	return false
}

@(private = "file")
relay_authority :: proc(url: string) -> string {
	rest: string
	if len(url) >= 6 && strings.equal_fold(url[:6], "wss://") {
		rest = url[6:]
	} else if len(url) >= 5 && strings.equal_fold(url[:5], "ws://") {
		rest = url[5:]
	}
	if end := strings.index_any(rest, "/?#"); end >= 0 {return rest[:end]}
	return rest
}

@(private = "file")
published_onion_warning :: proc() -> string {
	return tr(
		"Onion relays aren't supported in published relay lists, even with a SOCKS5 proxy. Choose another relay.",
	)
}

@(private = "file")
relay_add_valid :: proc(ui: ^Ui_State, client: ^marmot.Client, value: []u8, focus: Focus) -> bool {
	url := strings.trim_space(string(value))
	host := relay_authority(url)
	valid :=
		host != "" &&
		!strings.contains_any(url, " \t\r\n") &&
		!strings.contains(host, "@") &&
		host[0] != ':'
	if valid {
		switch relay_onion_policy(client, url) {
		case .Onion:
			ui.focus = focus
			set_status(ui, published_onion_warning(), .Error)
			return false
		case .Malformed:
			valid = false
		case .Other, .Invalid:
		}
	}
	if !valid {
		relay_error_focus = focus
		relay_error_hash = hash.fnv64a(value)
	}
	return valid
}

@(private = "file")
relay_input_error :: proc(focus: Focus, value: []u8) {
	if relay_error_focus != focus || relay_error_hash != hash.fnv64a(value) {return}
	nendo.text(
		tr("Couldn't add that relay. Enter a valid address such as wss://relay.example.com."),
		{font = FONT_BODY, size = 12, color = DANGER},
	)
}

@(private = "file")
relay_host_is_onion :: proc(url: string) -> bool {
	host := relay_authority(strings.trim_space(url))
	// WebSocket URL parsers treat a backslash as a path separator.
	if end := strings.index_byte(host, '\\'); end >= 0 {host = host[:end]}
	if at := strings.last_index_byte(host, '@'); at >= 0 {host = host[at + 1:]}
	if host == "" || host[0] == '[' {return false}
	if port := strings.index_byte(host, ':'); port >= 0 {host = host[:port]}
	if strings.contains(host, "%") {
		decoded, ok := net.percent_decode(host, context.temp_allocator)
		if !ok {return false}
		host = decoded
	}
	host = strings.trim_right(host, ".")
	return(
		len(host) > len(".onion") &&
		strings.equal_fold(host[len(host) - len(".onion"):], ".onion") \
	)
}

@(private)
Relay_Onion_Policy :: enum {
	Other,
	Invalid,
	Malformed,
	Onion,
}

@(private)
relay_onion_policy :: proc(client: ^marmot.Client, url: string) -> Relay_Onion_Policy {
	// Use the same parser as published and signer relay admission, without dialing.
	if client != nil && strings.index_byte(url, 0) < 0 {
		endpoint := [1]cstring{strings.clone_to_cstring(url, context.temp_allocator)}
		result: ^marmot.Relay_Endpoint_Classification_List
		if marmot.classify_relay_endpoints(client, raw_data(endpoint[:]), 1, &result) == .OK {
			defer marmot.relay_endpoint_classification_list_free(result)
			entry := &result.items[0]
			if entry.normalized_endpoint != nil {
				return relay_host_is_onion(string(entry.normalized_endpoint)) ? .Onion : .Other
			}
			return relay_host_is_onion(url) ? .Malformed : .Invalid
		}
	}
	return .Other
}

@(private = "file")
fetch_onion_warning :: proc(ui: ^Ui_State) -> string {
	// Curl may inherit another proxy. Even a configured proxy may not support Tor.
	active := os.get_env("WN_SOCKS5_PROXY", context.temp_allocator)
	if socks5_proxy_valid(active) {
		if active != ui.prefs.socks5_proxy {
			return tr(
				"Your saved SOCKS5 changes won't apply until you restart White Noise. This onion relay needs a proxy that can reach Tor.",
			)
		}
		return tr(
			"The SOCKS5 proxy from startup is active. Saved changes take effect after you restart White Noise. This onion relay needs a proxy that can reach Tor.",
		)
	}
	if socks5_proxy_valid(ui.prefs.socks5_proxy) {
		return tr(
			"Your saved SOCKS5 proxy isn't active yet. Restart White Noise to apply it. This onion relay needs a proxy that can reach Tor.",
		)
	}
	return tr(
		"White Noise has no active SOCKS5 proxy configured. This onion relay needs a proxy that can reach Tor.",
	)
}

// ── Render ──────────────────────────────────────────────────────────

settings_network :: proc(ui: ^Ui_State) {
	account_busy := settings_account_busy(ui)
	if !account_busy && !ui.profile_pending {
		if relay_list_contains(ui.profile.nip65[:], ui.relay_input[:]) {clear(&ui.relay_input)}
		if relay_list_contains(ui.profile.inbox[:], ui.inbox_input[:]) {clear(&ui.inbox_input)}
	}
	narrow := settings_body_width(ui) < 400
	settings_group(tr("Relay status"))
	if nendo.box(nendo.id("NetworkStatusGroup"))(settings_box()) {
		status := settings_line()
		if settings_body_width(ui) < 260 {status = settings_row(true)}
		if nendo.box(nendo.id("RowNetStatus"))(status) {
			if nendo.box(nendo.id("NetworkConnectionSummary"))(
			{width = nendo.grow(), gap = 8, align = {y = .Center}},
			) {
				dot := ui.health_ok && ui.health.connected > 0 ? ACCENT : TEXT_DIM
				if nendo.box(nendo.id("NetDot"))(
				{width = nendo.fixed(7), height = nendo.fixed(7), color = dot, radius = rr(4)},
				) {}
				nendo.text(health_line(ui), {font = FONT_TITLE, size = 13, color = TEXT})
			}
			settings_button(
				"NetRefresh",
				tr("Refresh"),
				{},
				health_checking ? .Disabled : .Enabled,
			)
		}
		if health_checking {
			nendo.text(tr("Checking relays..."), {font = FONT_BODY, size = 13, color = TEXT})
			busy_bar("NetRefreshProgress")
		}
		if detail := health_detail(ui); detail != "" {
			nendo.text(detail, {font = FONT_BODY, size = 11, color = TEXT_DIM})
		}
	}

	remove_outbox := ui.profile_pending ? "" : "RelayRemove"
	remove_inbox := ui.profile_pending ? "" : "InboxRemove"
	relay_action: Settings_Control_State = ui.profile_pending ? .Disabled : .Enabled
	settings_group(tr("Published outbox relays"))
	if nendo.box(nendo.id("NetworkOutboxGroup"))(settings_box()) {
		nendo.text(tr("Where you publish."), {font = FONT_BODY, size = 11, color = TEXT_DIM})
		if ui.profile_pending {
			nendo.text(
				tr("Loading your outbox relays..."),
				{font = FONT_BODY, size = 13, color = TEXT},
			)
			busy_bar("OutboxLoadProgress")
		} else if len(ui.profile.nip65) == 0 {
			nendo.text(
				tr("No relay list published."),
				{font = FONT_BODY, size = 13, color = TEXT_DIM},
			)
		}
		for relay, i in ui.profile.nip65 {
			relay_row("RelayRow", "RelayCopy", remove_outbox, u32(i), relay)
		}
		if nendo.box(nendo.id("AddRelayRow"))(
		{
			width = nendo.grow(),
			direction = narrow ? .Column : .Row,
			gap = 6,
			align = {y = .Center},
		},
		) {
			settings_input(
				ui,
				"RelayBox",
				&ui.relay_input,
				tr("Enter a relay URL (wss://…)"),
				ui.focus == .Relay,
			)
			settings_button("AddRelayBtn", tr("Add"), state = relay_action)
		}
		relay_input_error(.Relay, ui.relay_input[:])
	}

	settings_group(tr("Published inbox relays"))
	if nendo.box(nendo.id("NetworkInboxGroup"))(settings_box()) {
		nendo.text(tr("Where peers reach you."), {font = FONT_BODY, size = 11, color = TEXT_DIM})
		if ui.profile_pending {
			nendo.text(
				tr("Loading your inbox relays..."),
				{font = FONT_BODY, size = 13, color = TEXT},
			)
			busy_bar("InboxLoadProgress")
		} else if len(ui.profile.inbox) == 0 {
			nendo.text(tr("No inbox relays."), {font = FONT_BODY, size = 13, color = TEXT_DIM})
		}
		for relay, i in ui.profile.inbox {
			relay_row("InboxRow", "InboxCopy", remove_inbox, u32(i), relay)
		}
		if nendo.box(nendo.id("AddInboxRow"))(
		{
			width = nendo.grow(),
			direction = narrow ? .Column : .Row,
			gap = 6,
			align = {y = .Center},
		},
		) {
			settings_input(
				ui,
				"InboxBox",
				&ui.inbox_input,
				tr("Enter a relay URL (wss://…)"),
				ui.focus == .Inbox,
			)
			settings_button("AddInboxBtn", tr("Add"), state = relay_action)
		}
		relay_input_error(.Inbox, ui.inbox_input[:])
	}

	if nendo.box(nendo.id("NetworkSyncGroup"))(settings_box()) {
		recovery := settings_line()
		if narrow {recovery = settings_row(true)}
		if nendo.box(nendo.id("RowRepublish"))(recovery) {
			row_labels(
				tr("Republish relay lists"),
				tr(
					"Re-broadcasts your outbox and inbox relay lists. Use this if peers can't find you.",
				),
			)
			settings_button(
				"RepublishBtn",
				tr("Republish"),
				{},
				account_busy ? .Disabled : .Enabled,
			)
		}
	}

	settings_group(tr("Event fetch relays"))
	if nendo.box(nendo.id("NetworkFetchGroup"))(settings_box()) {
		nendo.text(
			tr(
				"Where linked Nostr events (nevent, note) are pulled from. Your chats never touch these.",
			),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
		if len(ui.prefs.fetch_relays) == 0 {
			nendo.text(
				tr(
					"No event fetch relays. Linked events load only from relays named in their links.",
				),
				{font = FONT_BODY, size = 13, color = TEXT_DIM},
			)
		}
		for relay, i in ui.prefs.fetch_relays {
			relay_row("FetchRow", "FetchCopy", "FetchRemove", u32(i), relay)
		}
		if nendo.box(nendo.id("AddFetchRow"))(
		{
			width = nendo.grow(),
			direction = narrow ? .Column : .Row,
			gap = 6,
			align = {y = .Center},
		},
		) {
			settings_input(
				ui,
				"FetchBox",
				&ui.fetch_input,
				tr("Enter a relay URL (wss://…)"),
				ui.focus == .Fetch,
			)
			settings_button("AddFetchBtn", tr("Add"))
		}
		relay_input_error(.Fetch, ui.fetch_input[:])
	}

	settings_socks5(ui)
	settings_link_prefs(ui)

	settings_group(tr("Open events in"))
	if nendo.box(nendo.id("NetworkClientGroup"))(settings_box()) {
		nendo.text(
			fmt.tprintf(
				tr(
					"The web client an event card opens. For example %s. %s is replaced with the event id.",
				),
				DEFAULT_EVENT_CLIENT,
				"{id}",
			),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
		settings_input(
			ui,
			"ClientBox",
			&ui.client_input,
			DEFAULT_EVENT_CLIENT,
			ui.focus == .Client,
		)
	}

	settings_group(tr("Open git patches in"))
	if nendo.box(nendo.id("NetworkGitClientGroup"))(settings_box()) {
		nendo.text(
			tr("The ngit web client a patch card opens. That site receives the patch link."),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
		if nendo.box(nendo.id("GitClientChoices"))(
			settings_choices(nendo.id("GitClientChoices")),
		) {
			for name, git in GIT_CLIENT_NAMES {
				settings_option("GitClientChip", u32(git), name, ui.prefs.git_client == git)
			}
		}
	}
}

// Match the SDK's SocketAddr syntax without DNS lookups or accepting credentials.
@(private)
socks5_proxy_valid :: proc(endpoint: string) -> bool {
	if len(endpoint) == 0 {return false}
	host, port_text: string
	if endpoint[0] == '[' {
		end := strings.last_index(endpoint, "]:")
		if end < 2 {return false}
		host, port_text = endpoint[1:end], endpoint[end + 2:]
		for ch in host {
			if !(ch >= '0' && ch <= '9') &&
			   !(ch >= 'a' && ch <= 'f') &&
			   !(ch >= 'A' && ch <= 'F') &&
			   ch != ':' &&
			   ch != '.' {return false}
		}
		_, ok := net.parse_ip6_address(host)
		if !ok {return false}
		if strings.contains(host, ".") {
			last := strings.last_index(host, ":")
			if last < 0 || !socks5_ipv4_valid(host[last + 1:]) {return false}
		}
	} else {
		if strings.count(endpoint, ":") != 1 {return false}
		end := strings.last_index(endpoint, ":")
		host, port_text = endpoint[:end], endpoint[end + 1:]
		if !socks5_ipv4_valid(host) {return false}
	}
	if len(port_text) == 0 {return false}
	port := 0
	for ch in port_text {
		if ch < '0' || ch > '9' {return false}
		port = port * 10 + int(ch - '0')
		if port > 65535 {return false}
	}
	return port > 0
}

@(private = "file")
socks5_ipv4_valid :: proc(host: string) -> bool {
	// Rust SocketAddr rejects ambiguous leading zeros, even in decimal octets.
	start := 0
	pieces := 0
	for i in 0 ..= len(host) {
		if i < len(host) && host[i] != '.' {continue}
		piece := host[start:i]
		if len(piece) == 0 || len(piece) > 3 || (len(piece) > 1 && piece[0] == '0') {return false}
		value := 0
		for ch in piece {
			if ch < '0' || ch > '9' {return false}
			value = value * 10 + int(ch - '0')
		}
		if value > 255 {return false}
		pieces += 1
		start = i + 1
	}
	return pieces == 4
}

@(private)
settings_socks5 :: proc(ui: ^Ui_State) {
	if !ui.socks5_initialized {
		ui.socks5_enabled = ui.prefs.socks5_proxy != ""
		ui.socks5_auth = ui.prefs.socks5_auth
		append(&ui.socks5_input, ..transmute([]u8)ui.prefs.socks5_proxy)
		if ui.socks5_auth {
			credentials, ok := socks5_load_auth()
			ui.socks5_load_error = !ok
			if ok {
				append(&ui.socks5_username, ..transmute([]u8)credentials.username)
				append(&ui.socks5_password, ..transmute([]u8)credentials.password)
			}
			for value in ([2]string{credentials.username, credentials.password}) {mem.zero_slice(transmute([]u8)value)}
		}
		ui.socks5_initialized = true
		socks5_previous = socks5_hashes(ui)
		socks5_saved_auth = socks5_previous[1]
		socks5_edited = {}
		socks5_attempted = false
	}
	values := socks5_hashes(ui)
	for value, i in values {
		if value != socks5_previous[i] {socks5_edited[i] = true}
	}
	socks5_previous = values
	dirty := socks5_changed(ui)
	settings_group(tr("SOCKS5 proxy"))
	if nendo.box(nendo.id("NetworkProxyGroup"))(settings_box()) {
		settings_check(
			"TgSocks5",
			ui.socks5_enabled,
			tr("Use a SOCKS5 proxy"),
			tr("Save changes, then restart White Noise to apply them."),
		)
		if ui.socks5_enabled {
			settings_divider()
			settings_input(
				ui,
				"Socks5Box",
				&ui.socks5_input,
				"127.0.0.1:9050",
				ui.focus == .Socks5,
			)
			nendo.text(
				tr(
					"Numeric IP and port only: 127.0.0.1:9050 or [::1]:9050. No URLs or hostnames.",
				),
				{font = FONT_BODY, size = 11, color = TEXT_DIM},
			)
			settings_divider()
			settings_check(
				"TgSocks5Auth",
				ui.socks5_auth,
				tr("Use username and password"),
				tr("Your proxy credentials are stored in your encrypted vault."),
			)
			if ui.socks5_auth {
				credentials := settings_choices(nendo.id("Socks5Credentials"))
				if single_pane() {
					credentials.direction = .Column
					credentials.clip = {}
				}
				if nendo.box(nendo.id("Socks5Credentials"))(credentials) {
					gate_field(
						ui,
						"Socks5UserBox",
						&ui.socks5_username,
						ui.focus == .Socks5User,
						tr("Username"),
						.Plain,
					)
					gate_field(
						ui,
						"Socks5PasswordBox",
						&ui.socks5_password,
						ui.focus == .Socks5Password,
						tr("Password"),
					)
				}
			}
		}
		settings_divider()
		valid := socks5_form_valid(ui)
		settings_button(
			"SaveSocks5",
			tr("Save"),
			valid && dirty && ui.socks5_job == nil ? ACCENT : TEXT_DIM,
			valid && dirty && ui.socks5_job == nil ? .Enabled : .Disabled,
		)
		if !tap_size() {
			nendo.text(
				ui.socks5_login_open ? tr("Press Enter to save; Escape returns to account options.") : tr("Press Enter to save; Escape returns to Network & relays."),
				{font = FONT_BODY, size = 11, color = TEXT_DIM},
			)
		}
		status := ""
		if ui.socks5_job != nil {
			status = tr("Saving your proxy settings and encrypted credentials.")
			busy_bar("Socks5SaveProgress")
		} else if ui.socks5_save_error {
			status = tr("Couldn't save proxy credentials. Please try again.")
		} else if ui.socks5_load_error {
			status = tr("Couldn't load proxy credentials. Enter them again and save.")
		} else if ui.socks5_enabled &&
		   !socks5_proxy_valid(string(ui.socks5_input[:])) &&
		   (socks5_edited[0] || socks5_attempted) {
			status = tr(
				"Enter a numeric IPv4 or bracketed IPv6 address with a port from 1 to 65535.",
			)
		} else if !valid && (socks5_edited[1] || socks5_attempted) {
			status = tr("Enter a username and password, each up to 255 characters.")
		} else if dirty {
			status = tr("You have unsaved changes.")
		}
		if ui.socks5_saved && !dirty {
			if nendo.box(nendo.id("Socks5Saved"))(
			{width = nendo.grow(), padding = nendo.pad(10), color = SELECTED},
			) {
				nendo.text(
					tr("Saved. Restart White Noise to apply this connection setting."),
					{font = FONT_BODY, size = 13, color = TEXT},
				)
			}
		}
		if status != "" {
			nendo.text(status, {font = FONT_BODY, size = 11, color = TEXT_DIM})
		}
		nendo.text(
			tr(
				"Relay names are resolved by your proxy. Media host checks still use your local DNS.",
			),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
		external_note: string
		when ODIN_OS == .Windows {
			external_note = tr(
				"External browsers, other apps, and Windows app updates do not use this setting.",
			)
		} else {
			external_note = tr("External browsers and other apps do not use this setting.")
		}
		nendo.text(external_note, {font = FONT_BODY, size = 11, color = TEXT_DIM})
	}
}

@(private)
save_socks5 :: proc(ui: ^Ui_State) {
	socks5_attempted = true
	if ui.socks5_job != nil || !socks5_form_valid(ui) || !socks5_changed(ui) {return}
	job := new(Socks5_Work)
	job.address = strings.clone(ui.socks5_enabled ? string(ui.socks5_input[:]) : "")
	job.auth = ui.socks5_enabled && ui.socks5_auth
	if job.auth {
		credentials := Socks5_Credentials {
			string(ui.socks5_username[:]),
			string(ui.socks5_password[:]),
		}
		data, err := json.marshal(credentials)
		if err != nil {
			delete(job.address); free(job)
			ui.socks5_save_error = true
			return
		}
		job.credentials = data
	}
	job.worker = thread.create(proc(t: ^thread.Thread) {
		context.allocator = reload_allocator()
		defer free_all(context.temp_allocator)
		job := (^Socks5_Work)(t.data)
		job.err =
			job.auth ? vault_set(SOCKS5_VAULT_KEY, string(job.credentials)) : vault_remove(SOCKS5_VAULT_KEY)
		frame_wake()
	})
	job.worker.data = job
	ui.socks5_job = job
	ui.socks5_saved = false
	ui.socks5_save_error = false
	thread.start(job.worker)
}

@(private = "file")
SOCKS5_VAULT_KEY :: "network:socks5"

@(private)
SOCKS5_FIELDS :: bit_set[Focus]{.Socks5, .Socks5User, .Socks5Password}

@(private = "file")
Socks5_Credentials :: struct {
	username, password: string,
}

@(private)
Socks5_Work :: struct {
	worker:      ^thread.Thread,
	address:     string,
	credentials: []u8,
	auth:        bool,
	err:         Vault_Err,
}

@(private)
socks5_auth_valid :: proc(username, password: string) -> bool {
	for value in ([2]string{username, password}) {
		if len(value) < 1 ||
		   len(value) > 255 ||
		   strings.contains(value, "\x00") ||
		   !utf8.valid_string(value) {return false}
	}
	return true
}

@(private = "file")
socks5_form_valid :: proc(ui: ^Ui_State) -> bool {
	if !ui.socks5_enabled {return true}
	return(
		socks5_proxy_valid(string(ui.socks5_input[:])) &&
		(!ui.socks5_auth ||
				socks5_auth_valid(string(ui.socks5_username[:]), string(ui.socks5_password[:]))) \
	)
}

@(private = "file")
socks5_load_auth :: proc() -> (credentials: Socks5_Credentials, ok: bool) {
	data, found := vault_get(SOCKS5_VAULT_KEY, context.temp_allocator)
	defer mem.zero_slice(transmute([]u8)data)
	if !found {return}
	if json.unmarshal(transmute([]u8)data, &credentials, allocator = context.temp_allocator) !=
	   nil {return}
	ok = socks5_auth_valid(credentials.username, credentials.password)
	return
}

// Freeze credentials once per process, after unlock and before network workers.
@(private)
socks5_configure :: proc(ui: ^Ui_State) -> bool {
	credentials: Socks5_Credentials
	defer {for value in ([2]string{credentials.username, credentials.password}) {mem.zero_slice(transmute([]u8)value)}}
	if ui.prefs.socks5_proxy != "" && ui.prefs.socks5_auth {
		ok: bool
		credentials, ok = socks5_load_auth()
		if !ok {
			ui.login_error = strings.clone(
				tr("Couldn't load proxy credentials. Enter them again and save."),
			)
			return false
		}
	}
	keys := [2]string{"WN_SOCKS5_USERNAME", "WN_SOCKS5_PASSWORD"}
	values := [2]string{credentials.username, credentials.password}
	for key, i in keys {
		if os.set_env(key, values[i]) != nil {return false}
		when ODIN_OS == .Windows {
			if set_c_env(
				   strings.clone_to_cstring(key, context.temp_allocator),
				   strings.clone_to_cstring(values[i], context.temp_allocator),
			   ) !=
			   0 {return false}
		}
	}
	return true
}

@(private)
socks5_drain :: proc(ui: ^Ui_State) {
	job := ui.socks5_job
	if job == nil || !thread.is_done(job.worker) {return}
	thread.join(job.worker)
	thread.destroy(job.worker)
	ui.socks5_save_error = job.err != .None
	if job.err == .None {
		delete(ui.prefs.socks5_proxy)
		ui.prefs.socks5_proxy, job.address = job.address, ""
		ui.prefs.socks5_auth = job.auth
		ui.socks5_saved = true
		socks5_saved_auth = socks5_hashes(ui)[1]
		socks5_attempted = false
		socks5_edited = {}
		ui.socks5_load_error = false
		ui.settings_dirty = true
	}
	mem.zero_slice(job.credentials)
	delete(job.credentials)
	delete(job.address)
	free(job)
	ui.socks5_job = nil
}

@(private)
socks5_stop :: proc(ui: ^Ui_State) {
	if ui.socks5_job == nil {return}
	thread.join(ui.socks5_job.worker)
	socks5_drain(ui)
}

@(private)
socks5_fields :: proc(ui: ^Ui_State) {
	if ui.socks5_job != nil || !ui.socks5_enabled {return}
	if field_mouse(ui, &ui.socks5_input, "Socks5Box", 14) {ui.focus = .Socks5}
	if !ui.socks5_auth {return}
	if field_mouse(ui, &ui.socks5_username, "Socks5UserBox", 15) {ui.focus = .Socks5User}
	if clicked("Socks5PasswordBox") {ui.focus = .Socks5Password}
	if ui.focus in
	   SOCKS5_FIELDS {tab_focus([]Focus{.Socks5, .Socks5User, .Socks5Password}, &ui.focus)}
}

// Shared compact field; preserve input sizing and focus behavior across settings pages.
settings_input :: proc(
	ui: ^Ui_State,
	id: string,
	buf: ^[dynamic]u8,
	placeholder: string,
	active: bool,
	width: f32 = 0,
) {
	if nendo.box(nendo.id(id))(
	{
		width = width > 0 ? nendo.fixed(width) : nendo.grow(),
		height = nendo.fixed(settings_tap_size(30)),
		padding = {left = 8, right = 8},
		align = {y = .Center},
		color = ROW_BG,
		radius = rr(6),
		border = active ? focus_border(true) : {color = FIELD_BORDER, width = bw()},
	},
	) {
		field_text(ui, id, buf, placeholder, active, 14)
	}
}

@(private)
relay_row :: proc(row_id, copy_id, remove_id: string, index: u32, relay: string) {
	row := settings_row()
	row.direction = .Row
	row.gap = 8
	row.border = {
		color = FIELD_BORDER,
		width = {bottom = 1},
	}
	if nendo.box(nendo.id(row_id, index))(row) {
		if nendo.box(nendo.id_local("RelayAddress"))(
		{
			width = nendo.grow(),
			height = nendo.fixed(settings_tap_size(30)),
			align = {y = .Center},
			clip = {x = true, scroll = true},
		},
		) {
			nendo.text(relay, {font = FONT_BODY, size = 13, color = TEXT, wrap = .None})
			if hovered() {
				tooltip(relay)
			}
		}
		scrollbar(nendo.id_local("RelayAddress"))
		if copy_id != "" {
			settings_row_icon(
				relay_copy_id(copy_id, relay, index),
				ICON_COPY,
				tr("Copy relay URL"),
			)
		}
		if remove_id != "" {
			settings_row_icon(nendo.id(remove_id, index), ICON_TRASH, tr("Remove"), DANGER)
		}
	}
}

@(private)
relay_copy_id :: proc(group, url: string, index: u32) -> nendo.Id {
	// Fetch relays are local prefs and can contain duplicate URLs.
	return nendo.id(group, nendo.id(url, group == "FetchCopy" ? index : 0).id)
}

// "5 of 6 connected", or the pre-poll placeholder.
health_line :: proc(ui: ^Ui_State) -> string {
	if !ui.health_ok {
		return tr("Relay status unavailable")
	}
	return fmt.tprintf(tr("%d of %d connected"), ui.health.connected, ui.health.total_relays)
}

health_detail :: proc(ui: ^Ui_State) -> string {
	if !ui.health_ok {
		return ""
	}
	h := ui.health
	parts: [3]string
	count := 0
	if h.connecting > 0 {
		parts[count] = fmt.tprintf(tr("%d connecting"), h.connecting)
		count += 1
	}
	if waiting := h.initialized + h.pending; waiting > 0 {
		parts[count] = fmt.tprintf(tr("%d waiting to connect"), waiting)
		count += 1
	}
	if unavailable := h.disconnected + h.sleeping + h.terminated + h.banned; unavailable > 0 {
		parts[count] = fmt.tprintf(tr("%d not connected"), unavailable)
		count += 1
	}
	return strings.join(parts[:count], ", ", context.temp_allocator)
}

// ── Actions ─────────────────────────────────────────────────────────

health_refresh :: proc() {
	health_revision += 1
	health_wanted = true
	frame_wake()
}

@(private)
health_check :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if health_checking {return}
	if client == nil {
		set_status(ui, tr("Couldn't check your relays. Please try again."), .Error)
		return
	}
	health_checking = true
	health_refresh()
}

@(private = "file")
health_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	job := (^Health_Job)(t.data)
	out: ^marmot.Relay_Health
	if marmot.relay_health(job.client, &out) == .OK && out != nil {
		job.result = out^
		job.ok = true
		marmot.relay_health_free(out)
	}
	sync.atomic_store(&job.done, true)
	frame_wake()
}

@(private = "file")
health_drain :: proc(ui: ^Ui_State) {
	job := health_job
	if job == nil || !sync.atomic_load(&job.done) {return}
	if job.revision == health_revision {
		ui.health_ok = job.ok
		if job.ok {ui.health = job.result}
		if health_checking {
			health_checking = false
			if job.ok {
				set_status(ui, tr("Relays checked."), .Info)
			} else {
				set_status(ui, tr("Couldn't check your relays. Please try again."), .Error)
			}
		}
	}
	health_job_free()
}

@(private = "file")
health_job_free :: proc() {
	if health_job == nil {return}
	thread.join(health_job.worker)
	thread.destroy(health_job.worker)
	free(health_job)
	health_job = nil
}

@(private)
health_stop :: proc() {
	health_job_free()
	health_revision += 1
	health_wanted, health_checking = false, false
	health_last = -1
}

// Frame-loop poll; the Network page's Refresh button forces one. Runs
// everywhere because the rail's relay counter reads the same numbers.
health_tick :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	health_drain(ui)
	if client == nil || health_job != nil {return}
	now := rl.GetTime()
	due := health_last < 0 || now - health_last >= HEALTH_REFRESH_SECS
	if !due && !health_wanted {return}
	health_last = now
	health_wanted = false
	job := new(Health_Job)
	job.client = client
	job.revision = health_revision
	job.worker = thread.create(health_worker)
	job.worker.data = job
	health_job = job
	thread.start(job.worker)
}

// Replace and publish the kind-10050 inbox list, then re-read both
// lists (the setter returns them, but load_profile is the one path
// that owns ui.profile).
set_inbox_relays :: proc(ui: ^Ui_State, client: ^marmot.Client, relays: []cstring) {
	account_relays_start(ui, client, relays, .Inbox)
}

@(private)
relay_list_contains :: proc(relays: []string, input: []u8) -> bool {
	// Match the SDK's declaration identity: trimmed, otherwise exact strings.
	candidate := strings.trim_space(string(input))
	if candidate == "" {return false}
	for relay in relays {
		if strings.trim_space(relay) == candidate {return true}
	}
	return false
}

// Check syntax without resolving hosts. MDK separately enforces dial policy.
@(private)
relay_url_valid :: proc(url: string, strict_config := false) -> bool {
	authority := relay_authority(url)
	if authority == "" {return false}
	if strict_config && strings.count(url, "://") > 1 {return false}
	for ch, i in url {
		if unicode.is_space(ch) ||
		   unicode.is_control(ch) ||
		   strings.contains_rune("\\<>\"{}|^`", ch) {return false}
		if ch == '%' {
			if i + 2 >= len(url) {return false}
			for digit in url[i + 1:i + 3] {
				if !(digit >= '0' && digit <= '9') &&
				   !(digit >= 'a' && digit <= 'f') &&
				   !(digit >= 'A' && digit <= 'F') {return false}
			}
		}
	}
	if at := strings.index_byte(authority, '@'); at >= 0 {
		if strict_config || strings.count(authority, "@") != 1 {return false}
		authority = authority[at + 1:]
	}
	if len(authority) == 0 {return false}
	host, port: string
	if authority[0] == '[' {
		close := strings.index_byte(authority, ']')
		if close < 2 {return false}
		host = authority[1:close]
		_, ok := net.parse_ip6_address(host)
		if !ok {return false}
		if close + 1 < len(authority) {
			if authority[close + 1] != ':' {return false}
			port = authority[close + 2:]
			if len(port) == 0 {return false}
		}
	} else {
		host = authority
		if colon := strings.index_byte(authority, ':'); colon >= 0 {
			host, port = authority[:colon], authority[colon + 1:]
			if len(port) == 0 {return false}
		}
		if len(host) == 0 {return false}
		if strict_config {
			if !boot_relay_host_valid(host) {return false}
		} else {
			for i := 0; i < len(host); i += 1 {
				ch := host[i]
				if ch == '%' {
					ch = 0
					for digit in host[i + 1:i + 3] {
						value :=
							digit >= '0' && digit <= '9' ? digit - '0' : (digit | 32) - 'a' + 10
						ch = ch * 16 + u8(value)
					}
					i += 2
				}
				if ch <= ' ' ||
				   ch == 127 ||
				   strings.index_byte(":[]/\\?#@<>\"{}|^`", ch) >= 0 {return false}
			}
		}
	}
	if len(port) > 0 {
		n := 0
		for ch in port {
			if ch < '0' || ch > '9' {return false}
			n = n * 10 + int(ch - '0')
			if n > 65535 {return false}
		}
	}
	return true
}

// Boot accepts plain ASCII DNS labels, without IDNA conversion or IPv4
// shorthand. Bracketed IPv6 is checked by relay_url_valid.
@(private = "file")
boot_relay_host_valid :: proc(host: string) -> bool {
	if len(host) > 253 || strings.has_suffix(host, ".") {return false}
	last := host[strings.last_index_byte(host, '.') + 1:]
	decimal := strings.trim_left(last, "0123456789") == ""
	hex :=
		len(last) >= 2 &&
		strings.equal_fold(last[:2], "0x") &&
		strings.trim_left(last[2:], "0123456789abcdefABCDEF") == ""
	if decimal || hex {
		if strings.count(host, ".") != 3 {return false}
		_, ok := net.parse_ip4_address(host)
		return ok
	}

	labels := host
	for label in strings.split_iterator(&labels, ".") {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label) - 1] == '-' {
			return false
		}
		if len(label) >= 4 && strings.equal_fold(label[:4], "xn--") {return false}
		for ch in label {
			if !(ch >= 'a' && ch <= 'z' ||
				   ch >= 'A' && ch <= 'Z' ||
				   ch >= '0' && ch <= '9' ||
				   ch == '-') {
				return false
			}
		}
	}
	return true
}

@(private)
network_sync_event_client :: proc(ui: ^Ui_State) {
	value := string(ui.client_input[:])
	if value == ui.prefs.event_client {return}
	delete(ui.prefs.event_client)
	ui.prefs.event_client = strings.clone(value)
	ui.settings_dirty = true
}

// ── Clicks ──────────────────────────────────────────────────────────

handle_network :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	for list in ([3]struct {
			id:   string,
			urls: []string,
		}{{"RelayCopy", ui.profile.nip65[:]}, {"InboxCopy", ui.profile.inbox[:]}, {"FetchCopy", ui.prefs.fetch_relays[:]}}) {
		for relay, i in list.urls {
			if nendo.pointer_over(relay_copy_id(list.id, relay, u32(i))) {
				copy_text(ui, relay, tr("Relay URL copied"))
				return
			}
		}
	}
	if !ui.profile_pending &&
	   clicked("AddRelayBtn") &&
	   strings.trim_space(string(ui.relay_input[:])) != "" &&
	   !relay_add_valid(ui, client, ui.relay_input[:], .Relay) {return}
	if clicked("SaveSocks5") {
		save_socks5(ui)
		return
	}
	if clicked("NetRefresh") {
		if !health_checking {
			health_check(ui, client)
			reload_profile(ui, client)
		}
		return
	}
	if clicked("RepublishBtn") {
		if settings_account_busy(ui) {return}
		republish_relay_lists(ui, client)
		return
	}
	if !ui.profile_pending && clicked("AddInboxBtn") {
		if strings.trim_space(string(ui.inbox_input[:])) == "" {
			ui.focus = .Inbox
			ui.banner_seen = ""
			set_status(ui, tr("Enter a relay URL before adding it."), .Error)
			return
		}
		if !relay_add_valid(ui, client, ui.inbox_input[:], .Inbox) {return}
		if relay_list_contains(ui.profile.inbox[:], ui.inbox_input[:]) {
			ui.focus = .Inbox
			ui.banner_seen = ""
			set_status(ui, tr("This relay is already in your list."), .Info)
			return
		}
		relays := make([dynamic]cstring, context.temp_allocator)
		for relay in ui.profile.inbox {
			append(&relays, strings.clone_to_cstring(relay, context.temp_allocator))
		}
		append(
			&relays,
			strings.clone_to_cstring(string(ui.inbox_input[:]), context.temp_allocator),
		)
		set_inbox_relays(ui, client, relays[:])
		return
	}
	for relay, i in ui.profile.inbox {
		if nendo.pointer_over(nendo.id("InboxRemove", u32(i))) {
			confirm_ask(ui, .Remove_Inbox, relay, relay)
			return
		}
	}
	// Fetch relays are local prefs, with no confirm or relay round trip.
	if clicked("AddFetchBtn") {
		relay := strings.trim_space(string(ui.fetch_input[:]))
		if relay == "" {
			ui.focus = .Fetch
			ui.banner_seen = ""
			set_status(ui, tr("Enter a relay URL before adding it."), .Error)
			return
		}
		if !relay_url_valid(relay) {
			relay_error_focus = .Fetch
			relay_error_hash = hash.fnv64a(ui.fetch_input[:])
			ui.focus = .Fetch
			ui.banner_seen = ""
			set_status(
				ui,
				tr(
					"Couldn't add the relay. Enter a ws:// or wss:// URL with a host, such as wss://relay.example.com.",
				),
				.Error,
			)
			return
		}
		// The websocket shim selects TLS using the lowercase scheme.
		scheme := relay[2] == ':' ? "ws://" : "wss://"
		// Only classify the authority. Event-fetch paths aren't subject to SDK relay rules.
		host_url := relay[:len(scheme) + len(relay_authority(relay))]
		onion := relay_onion_policy(client, host_url) == .Onion
		append(&ui.prefs.fetch_relays, strings.concatenate({scheme, relay[len(scheme):]}))
		clear(&ui.fetch_input)
		save_settings(ui)
		if onion {set_status(ui, fetch_onion_warning(ui), .Info)}
		return
	}
	for i in 0 ..< len(ui.prefs.fetch_relays) {
		if clicked_indexed("FetchRemove", u32(i)) {
			delete(ui.prefs.fetch_relays[i])
			ordered_remove(&ui.prefs.fetch_relays, i)
			save_settings(ui)
			return
		}
	}
	for _, git in GIT_CLIENT_NAMES {
		if clicked_indexed("GitClientChip", u32(git)) {
			ui.prefs.git_client = git
			save_settings(ui)
			return
		}
	}
	handle_profile(ui, client) // outbox add/remove lives with the profile clicks
}

republish_relay_lists :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	account_job_start(account_job_new(ui, client, .Relays))
}

// Rail/status-bar counter: live connected-of-total once a health call
// has landed, the configured relay count before that.
relay_counter :: proc(ui: ^Ui_State) -> string {
	if ui.health_ok {
		return fmt.tprintf(tr("%d/%d RELAYS"), ui.health.connected, ui.health.total_relays)
	}
	return fmt.tprintf(tr("%d/%d RELAYS"), 0, len(DEFAULT_RELAYS))
}
