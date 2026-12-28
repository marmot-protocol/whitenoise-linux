package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:strings"
import "core:thread"
import "core:unicode"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(private)
SIGNER_CLIENT_NAME :: "White Noise"

@(private)
Login_Method :: enum {
	Menu,
	Existing,
	Import,
	Create,
	Bunker,
	Pair,
	Local, // a signer daemon on this computer (local_signer.odin)
}
@(private)
LOGIN_FIELD_METHODS :: bit_set[Login_Method]{.Import, .Bunker, .Pair}

@(private)
Nip46_State :: struct {
	state, detail, auth_url: string,
}
// The permission snapshot MDK requires the user to review, then approve
// verbatim, before a session may pair or connect.
@(private)
Nip46_Grants :: struct {
	version: u32,
	grants:  []string,
}
@(private)
Nip46_Account :: struct {
	account:          string,
	client:           ^marmot.Client,
	handle:           ^marmot.Nip46_Session,
	state:            Nip46_State,
	// A vault import needs approval before it can reconnect.
	grants:           Nip46_Grants,
	allowed:          bool,
	attach:           ^thread.Thread,
	attach_joined:    bool,
	registered:       bool,
	detach_pending:   bool,
	switch_requested: bool,
	attach_error:     string,
}
@(private)
nip46_accounts: [dynamic]^Nip46_Account
@(private = "file")
nip46_polled: f64

@(private)
nip46_find :: proc(account: string) -> ^Nip46_Account {
	for item in nip46_accounts {if item.account == account {return item}}
	return nil
}
// account defaults to the active one.
@(private)
account_local :: proc(ui: ^Ui_State, account := "") -> bool {
	ref := account != "" ? account : ui.account_ref
	for row in ui.accounts {if row.id_hex == ref {return row.local && !row.external}}
	return false
}
@(private)
nip46_review :: proc(handle: ^marmot.Nip46_Session) -> (grants: Nip46_Grants, err: string) {
	text: cstring
	if marmot.nip46_review_grants(handle, &text) != .OK {return {}, marmot.last_error()}
	defer marmot.string_free(text)
	if json.unmarshal(transmute([]u8)string(text), &grants) != nil {
		nip46_grants_free(&grants)
		return {}, strings.clone(tr("Couldn't read the signer permissions. Please try again."))
	}
	return grants, ""
}
@(private)
nip46_approve :: proc(handle: ^marmot.Nip46_Session, grants: Nip46_Grants) -> string {
	list := make([]cstring, len(grants.grants), context.temp_allocator)
	for grant, i in grants.grants {list[i] = strings.clone_to_cstring(grant, context.temp_allocator)}
	if marmot.nip46_approve_grants(handle, grants.version, raw_data(list), uint(len(list))) !=
	   .OK {return marmot.last_error()}
	return ""
}
@(private)
nip46_grants_free :: proc(grants: ^Nip46_Grants) {
	for grant in grants.grants {delete(grant)}
	delete(grants.grants); grants^ = {}
}
@(private)
nip46_restore :: proc(client: ^marmot.Client) {
	marmot.local_signer_set_secret_callback(local_signer_secret_issued)
	accounts: ^marmot.Account_Summary_List
	if marmot.list_accounts(client, &accounts) != .OK {return}
	defer marmot.account_summary_list_free(accounts)
	for i in 0 ..< accounts.len {
		row := accounts.items[i]
		if !row.external_signing || row.signed_out {continue}
		account := string(row.account_id_hex)
		if local_signer_restore(client, account) {continue}
		if item := nip46_recover(client, row.account_id_hex); item != nil {
			append(&nip46_accounts, item)
		}
	}
}

@(private)
nip46_recover :: proc(client: ^marmot.Client, account: cstring) -> ^Nip46_Account {
	handle: ^marmot.Nip46_Session
	registered := marmot.nip46_resume(client, account, &handle) == .OK
	grants: Nip46_Grants
	if !registered {
		descriptor, found := vault_get(fmt.tprintf("nip46:%s", string(account)))
		if !found {return nil}
		defer {mem.zero_slice(transmute([]u8)descriptor); delete(descriptor)}
		config := strings.clone_to_cstring(descriptor)
		defer {mem.zero_slice(transmute([]u8)string(config)); delete(config)}
		if marmot.nip46_new(client, config, &handle) != .OK {return nil}
		err: string
		grants, err = nip46_review(handle)
		if err != "" {
			delete(err)
			marmot.nip46_free(handle)
			return nil
		}
	}
	item := new(Nip46_Account)
	item.account, item.client = strings.clone(string(account)), client
	item.state.state = strings.clone("connecting")
	item.handle, item.registered, item.grants = handle, registered, grants
	item.detach_pending = !registered
	return item
}

@(private)
nip46_backup :: proc(item: ^Nip46_Account) -> string {
	descriptor: cstring
	if marmot.nip46_export(item.handle, &descriptor) != .OK {
		err := marmot.last_error()
		nip46_snapshot(item.handle, &item.state)
		if item.state.state != "logged_out" {return err}
		delete(err)
		return ""
	}
	defer {mem.zero_slice(transmute([]u8)string(descriptor)); marmot.string_free(descriptor)}
	if vault_set(fmt.tprintf("nip46:%s", item.account), string(descriptor)) != .None {
		return strings.clone(
			tr("Couldn't save your signer session in the encrypted vault. Please try again."),
		)
	}
	return ""
}
@(private = "file")
nip46_attach_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	item := (^Nip46_Account)(t.data)
	if item.allowed {
		item.attach_error = nip46_approve(item.handle, item.grants)
		if item.attach_error != "" {return}
	}
	user: cstring
	if marmot.nip46_connect(item.handle, &user) !=
	   .OK {item.attach_error = marmot.last_error(); return}
	marmot.string_free(user)
	account := strings.clone_to_cstring(item.account, context.temp_allocator)
	// A failed delete can leave a removal marker that blocks registration.
	if item.detach_pending {
		if marmot.nip46_remove(item.client, account) != .OK {
			item.attach_error = marmot.last_error()
			return
		}
		// Register can bind this handle before returning an error.
		item.detach_pending = false
	}
	if marmot.nip46_register(item.client, account, item.handle) != .OK {
		item.attach_error = marmot.last_error()
		return
	}
	item.registered = true
	// MDK now keeps the credentials; the vault copy only served the import.
	if vault_remove(fmt.tprintf("nip46:%s", item.account)) !=
	   .None {item.attach_error = strings.clone(tr("Your signer is connected, but its old record could not be removed from the encrypted vault."))}
}
// The user allowed a pending import's permissions: approve, connect, register.
@(private)
nip46_allow :: proc(item: ^Nip46_Account) {
	if item.attach != nil || len(item.grants.grants) == 0 {return}
	item.allowed = true
	nip46_attach_start(item)
}
@(private)
nip46_attach_start :: proc(item: ^Nip46_Account) {
	item.attach_joined = false
	item.attach = thread.create(
		nip46_attach_worker,
	); item.attach.data = item; thread.start(item.attach)
}
@(private)
nip46_cancel_all :: proc() {
	if auth_job != nil && auth_job.session != nil {marmot.nip46_cancel(auth_job.session)}
	for item in nip46_accounts {marmot.nip46_cancel(item.handle)}
}
@(private)
nip46_stop :: proc() {
	for item in nip46_accounts {nip46_account_free(item)}
	delete(nip46_accounts); nip46_accounts = {}; nip46_polled = 0
}
@(private)
nip46_account_free :: proc(item: ^Nip46_Account) {
	if item.attach !=
	   nil {if !item.attach_joined {thread.join(item.attach)}; thread.destroy(item.attach)}
	marmot.nip46_free(item.handle)
	delete(item.account); delete(item.attach_error)
	nip46_grants_free(&item.grants)
	nip46_state_free(&item.state); free(item)
}
@(private)
nip46_state_free :: proc(state: ^Nip46_State) {
	delete(state.state); delete(state.detail); delete(state.auth_url); state^ = {}
}
@(private)
nip46_snapshot :: proc(handle: ^marmot.Nip46_Session, state: ^Nip46_State) {
	text: cstring
	if marmot.nip46_state(handle, &text) != .OK || text == nil {return}
	defer marmot.string_free(text)
	value: Nip46_State
	if json.unmarshal(transmute([]u8)string(text), &value) != nil {return}
	nip46_state_free(state); state^ = value
}
@(private)
nip46_tick :: proc(ui: ^Ui_State) {
	for item in nip46_accounts {
		if account_departing(item.account) {continue}
		if item.attach != nil && thread.is_done(item.attach) {
			if !item.attach_joined {thread.join(item.attach)}
			thread.destroy(item.attach); item.attach = nil
			if item.registered {nip46_grants_free(&item.grants)}
			item.allowed = false
			if item.attach_error != "" {
				set_status(ui, strings.clone(nip46_detail(item.attach_error)), .Error)
				delete(item.attach_error); item.attach_error = ""
				item.switch_requested = item.switch_requested && item.registered
			}
		}
		// Boot asks to open the last account once its signer is usable.
		if item.switch_requested && item.attach == nil && item.registered {
			item.switch_requested = false
			switch_account(ui, item.client, item.account)
		}
	}
	if rl.GetTime() - nip46_polled < 0.5 {return}
	nip46_polled = rl.GetTime()
	if auth_job != nil &&
	   auth_job.session != nil {nip46_snapshot(auth_job.session, &auth_job.signer_state)}
	for item in nip46_accounts {
		if account_departing(item.account) {continue}
		nip46_snapshot(item.handle, &item.state)
	}
}
@(private)
nip46_label :: proc(state: string) -> string {
	switch state {
	case "ready":
		return tr("Signer connected")
	case "approval":
		return tr("Waiting for signer approval")
	case "connecting":
		return tr("Connecting to your signer")
	case "reconnecting":
		return tr("Reconnecting to your signer")
	case "listening":
		return tr("Waiting for your signer")
	case "permission_approval":
		return tr("Review signer permissions")
	case "disconnected":
		return tr("Signer disconnected")
	case "cancelled":
		return tr("Signer cancelled")
	case "logged_out":
		return tr("Signer signed out")
	}
	return tr("Signer unavailable")
}
@(private)
nip46_auth_url :: proc(ui: ^Ui_State, url: string) {
	if !strings.has_prefix(url, "https://") && !strings.has_prefix(url, "http://") {return}
	// Approval is always explicit, never launched by receiving an event.
	ask_link(ui, url)
}

// detail is MDK's NIP-46 error text, from state JSON or last_error.
@(private)
nip46_detail :: proc(detail: string) -> string {
	if strings.contains(detail, "directory lookup did not complete") {
		return tr(
			"Couldn't find your account on the relays. Check your relay settings and try again.",
		)
	}
	switch detail {
	case "remote signer unavailable":
		return tr("Your signer is unavailable.")
	case "remote signer disconnected":
		return tr("Your signer is disconnected.")
	case "NIP-46 permissions require explicit approval",
	     "remote signer permissions require approval":
		return tr("Allow the signer permissions to continue.")
	case "remote signer request cancelled":
		return tr("The signer request was cancelled.")
	case "remote signer session logged out":
		return tr("Your signer session has ended.")
	case "remote signer rejected the request":
		return tr("Your signer rejected the request.")
	case "remote signer request timed out":
		return tr("Couldn't reach your signer. Please try again.")
	case "remote signer identity or signed event mismatch":
		return tr("Couldn't verify your signer. Reconnect to the intended signer.")
	case "remote signer method unsupported", "remote signer does not support the method":
		return tr(
			"Couldn't complete the signer request. Use a signer that supports this operation.",
		)
	case "remote signer request queue full", "remote signer is busy":
		return tr("Couldn't send the signer request. Wait a moment and try again.")
	case "NIP-46 credential storage failed", "remote signer credential storage failed":
		return tr("Couldn't save your signer session in the encrypted vault. Please try again.")
	case "invalid NIP-46 process proxy configuration", "invalid proxy configuration":
		return tr("Check your proxy settings and try again.")
	case "NIP-46 relay publication failed", "remote signer request publication failed":
		return tr("Couldn't publish the signer request. Check your relay settings and try again.")
	case "invalid NIP-46 configuration or protocol response",
	     "no matching active NIP-46 request",
	     "remote signer request not found":
		return tr("Couldn't complete the signer request. Please try again.")
	}
	return detail
}

// One line per grant kind; MDK's grants are sign_event:<kind> and nip44_*.
@(private)
nip46_grants_ui :: proc(grants: Nip46_Grants) {
	kinds := make([dynamic]string, context.temp_allocator)
	for grant in grants.grants {
		if strings.has_prefix(grant, "sign_event:") {append(&kinds, grant[len("sign_event:"):])}
	}
	style := nendo.Text_Style {
		font  = FONT_BODY,
		size  = 12,
		color = TEXT_DIM,
	}
	if len(kinds) > 0 {
		nendo.text(
			fmt.tprintf(
				tr("Sign events of these kinds: %s"),
				strings.join(kinds[:], ", ", context.temp_allocator),
			),
			style,
		)
	}
	for grant in grants.grants {
		switch {
		case strings.has_prefix(grant, "sign_event:"):
		case grant == "nip44_encrypt":
			nendo.text(tr("Encrypt with NIP-44"), style)
		case grant == "nip44_decrypt":
			nendo.text(tr("Decrypt with NIP-44"), style)
		case:
			nendo.text(grant, style)
		}
	}
}

@(private)
nip46_status_ui :: proc(ui: ^Ui_State, account: string, index: u32) {
	if local := local_signer_find(account); local != nil {
		nendo.text(
			fmt.tprintf(tr("Signs through %s"), local_signer_label(local.name)),
			{font = FONT_BODY, size = 11, color = TEXT_DIM},
		)
		return
	}
	item := nip46_find(account)
	if item ==
	   nil {nendo.text(tr("Signer unavailable. Reconnect from Add account."), {font = FONT_BODY, size = 11, color = TEXT_DIM}); return}
	state := item.state.state == "ready" && item.attach != nil ? "connecting" : item.state.state
	nendo.text(
		nip46_label(state),
		{font = FONT_BODY, size = 11, color = state == "ready" ? ACCENT : TEXT_DIM},
	)
	if item.state.detail !=
	   "" {nendo.text(nip46_detail(item.state.detail), {font = FONT_BODY, size = 11, color = TEXT_DIM})}
}
@(private)
login_pair_clear :: proc(ui: ^Ui_State) {
	if ui.login_qr != nil {rl.UnloadTexture(ui.login_qr^); free(ui.login_qr); ui.login_qr = nil}
	session_string_forget(&ui.login_uri)
}

@(private = "file")
bunker_onion_policy :: proc(client: ^marmot.Client, input: string) -> Relay_Onion_Policy {
	for ch in input {
		if unicode.is_control(ch) {return .Other}
	}
	input := strings.trim(input, " ")
	query_at := strings.index_byte(input, '?')
	scheme :: "bunker://"
	if query_at != len(scheme) + 64 ||
	   len(input) > 40 * 1024 ||
	   !strings.has_prefix(input, scheme) ||
	   strings.contains(input, "#") {return .Other}
	for digit in input[len(scheme):query_at] {
		if !(digit >= '0' && digit <= '9') &&
		   !(digit >= 'a' && digit <= 'f') &&
		   !(digit >= 'A' && digit <= 'F') {return .Other}
	}
	query := input[query_at + 1:]
	policy: Relay_Onion_Policy
	relay_count := 0
	secret_present := false
	for pair in strings.split_iterator(&query, "&") {
		if pair == "" {continue}
		equals := strings.index_byte(pair, '=')
		if equals < 0 {return .Other}
		key := pair[:equals]
		if strings.contains(key, "%") {
			decoded, ok := net.percent_decode(key, context.temp_allocator)
			if !ok {return .Other}
			key = decoded
		}
		if key != "secret" && key != "relay" {return .Other}
		value := pair[equals + 1:]
		if key == "relay" {value, _ = strings.replace_all(value, "+", " ", context.temp_allocator)}
		decoded: string
		if strings.contains(value, "%") {
			if strings.contains(value, "%%") {return .Other}
			ok: bool
			decoded, ok = net.percent_decode(value, context.temp_allocator)
			if !ok {return .Other}
			value = decoded
		}
		defer mem.zero_slice(transmute([]u8)decoded)
		for ch in value {
			if unicode.is_control(ch) || ch == '\uFFFD' {return .Other}
		}
		if key == "secret" {
			if value == "" || len(value) > 1024 || secret_present {return .Other}
			secret_present = true
			continue
		}
		relay_count += 1
		if value == "" || len(value) > 2048 || relay_count > 16 {return .Other}
		relay_policy := relay_onion_policy(client, value)
		if relay_policy == .Invalid {return .Invalid}
		if relay_policy == .Malformed || policy == .Other {
			policy = relay_policy
		}
	}
	return policy
}

@(private)
signer_relay_warning :: proc(
	client: ^marmot.Client,
	method: Login_Method,
	input: string,
) -> string {
	if strings.trim_space(input) == "" {return ""}
	policy :=
		method == .Bunker ? bunker_onion_policy(client, input) : relay_onion_policy(client, input)
	switch policy {
	case .Onion:
		return tr(
			"Couldn't use this signer relay. Remote signing doesn't support onion relays, even with a SOCKS5 proxy. Choose another relay.",
		)
	case .Malformed:
		return tr(
			"Couldn't use that signer relay. Enter a valid address such as wss://relay.example.com.",
		)
	case .Other, .Invalid:
		return ""
	}
	return ""
}

// Opens the session offline and stops on the permission review; the
// sign-in worker approves, pairs and connects after "Allow and connect".
@(private)
start_remote_auth :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	method: Login_Method,
	input: string,
) {
	if auth_job != nil {return}
	config: []u8
	if method == .Bunker {
		config, _ = json.marshal(struct {
				uri, name: string,
			}{input, SIGNER_CLIENT_NAME}, allocator = context.temp_allocator)
	} else {
		relays := []string{input}
		config, _ = json.marshal(struct {
				relays: []string,
				name:   string,
			}{relays, SIGNER_CLIENT_NAME}, allocator = context.temp_allocator)
	}
	handle: ^marmot.Nip46_Session
	config_c := strings.clone_to_cstring(string(config))
	defer {mem.zero_slice(config); mem.zero_slice(transmute([]u8)string(config_c))
		delete(config_c)}
	if marmot.nip46_new(client, config_c, &handle) != .OK {
		ui.login_error = marmot.last_error(); return
	}
	grants, err := nip46_review(handle)
	if err != "" {ui.login_error = err; marmot.nip46_free(handle); return}
	login_pair_clear(ui)
	start_auth(ui, client, "", method, handle)
	auth_job.grants = grants
}

// The pairing offer landed: show its code while the worker connects.
@(private)
login_pair_show :: proc(ui: ^Ui_State, uri: string) {
	login_pair_clear(ui)
	ui.login_uri = strings.clone(uri)
	if image, ok := qr_image(ui.login_uri);
	   ok {ui.login_qr = new(rl.Texture2D); ui.login_qr^ = rl.LoadTextureFromImage(image)}
}
