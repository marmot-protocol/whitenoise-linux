package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// Sign in as the account a signer daemon on this computer holds (Din's
// nostrd, Amber Desktop), over its NIP-5F socket. The key never reaches
// White Noise; the signer asks its user before it signs for us.
//
//   login menu ─► probe every 5 s ─► "Use your Din account"
//   click ─► worker: get the account (the signer prompts)
//            worker: login (signs relay lists and a key package) ─► land
//   boot ─► register each saved account (no signer contact)
//
// Inside Din, DIN_NOSTRD_SOCKET names nostrd's socket. Elsewhere the
// socket is where NIP-5F signers listen. The vault keeps
// local-signer:<hex> = {"path","name","secret"} for each account, so boot
// can attach the signer again; secret is what Amber issues at approval.

@(private = "file")
LOCAL_SIGNER_CLIENT :: "White Noise"

// Written by the sign-in worker with atomics; the card shows the step.
@(private)
Local_Step :: enum u32 {
	Approval,
	Login,
	Done,
}
@(private)
local_step :: proc(job: ^Auth_Job) -> Local_Step {
	return sync.atomic_load(&job.local_step)
}

@(private = "file")
Local_Signer_Record :: struct {
	path, name, secret: string,
}

// Accounts whose signer is attached this run. name is the signer's
// display name, "" when it gave none.
@(private)
Local_Signer_Account :: struct {
	account, name: string,
}
@(private)
local_signer_accounts: [dynamic]Local_Signer_Account

// The last probe, owned by the UI thread: whether a signer answers at
// local_signer_path, and its display name ("Din" inside Din).
@(private)
local_signer_found: bool
@(private)
local_signer_path: string
@(private)
local_signer_name: string

@(private = "file")
Probe :: struct {
	path, name: string,
	din, found: bool,
}
@(private = "file")
probe_thread: ^thread.Thread
@(private = "file")
probe_job: Probe
@(private = "file")
probe_at: f64

@(private = "file")
local_signer_key :: proc(account: string) -> string {
	return fmt.tprintf("local-signer:%s", account)
}

// Where a local signer listens, and whether Din named it.
@(private = "file")
local_signer_socket :: proc() -> (path: string, din: bool) {
	when ODIN_OS == .Windows {
		return "", false
	} else {
		if din_socket := os.get_env("DIN_NOSTRD_SOCKET", context.temp_allocator);
		   din_socket != "" {return strings.clone(din_socket), true}
		home := os.get_env("HOME", context.temp_allocator)
		if home == "" {return "", false}
		return strings.concatenate({home, "/.local/share/nostr/signer.sock"}), false
	}
}

// The signer's name in copy: "Din", "Amber", or "your signer".
@(private)
local_signer_label :: proc(name: string) -> string {
	return name != "" ? name : tr("your signer")
}

@(private)
local_signer_find :: proc(account: string) -> ^Local_Signer_Account {
	for &item in local_signer_accounts {if item.account == account {return &item}}
	return nil
}

@(private = "file")
probe_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Probe)(t.data)
	name: cstring
	if marmot.local_signer_probe(strings.clone_to_cstring(job.path, context.temp_allocator), &name) !=
	   .OK {return}
	job.found = true
	job.name = strings.clone(job.din ? "Din" : string(name))
	marmot.string_free(name)
}

// Frame tick: while the login menu shows, check every 5 s whether a signer
// answers, so the option appears when one starts and goes when it stops.
@(private)
local_signer_tick :: proc(ui: ^Ui_State) {
	if probe_thread != nil {
		if !thread.is_done(probe_thread) {return}
		thread.join(probe_thread); thread.destroy(probe_thread); probe_thread = nil
		delete(local_signer_path); delete(local_signer_name)
		local_signer_found = probe_job.found
		local_signer_path, local_signer_name = probe_job.path, probe_job.name
		probe_job = {}
		return
	}
	login_shown := ui.account_ref == "" || ui.add_account_open
	if !login_shown || auth_job != nil || ui.login_method != .Menu {return}
	now := rl.GetTime()
	if probe_at != 0 && now - probe_at < 5 {return}
	probe_at = now
	path, din := local_signer_socket()
	if path == "" {return}
	probe_job = {
		path = path,
		din  = din,
	}
	probe_thread = thread.create(probe_worker)
	probe_thread.data = &probe_job
	thread.start(probe_thread)
}

// Session stop, after local_signer_cancel_all ended pending requests.
@(private)
local_signer_stop :: proc() {
	if probe_thread != nil {
		thread.join(probe_thread); thread.destroy(probe_thread); probe_thread = nil
		delete(probe_job.path); delete(probe_job.name); probe_job = {}
	}
	delete(local_signer_path); delete(local_signer_name)
	local_signer_path, local_signer_name, local_signer_found, probe_at = "", "", false, 0
	for item in local_signer_accounts {delete(item.account); delete(item.name)}
	delete(local_signer_accounts); local_signer_accounts = {}
}

// The strings live in the temp allocator; local_signer_config_wipe erases
// the secret after the call.
@(private)
local_signer_config :: proc(path, secret: string) -> marmot.Local_Signer_Config {
	return {
		socket_path = strings.clone_to_cstring(path, context.temp_allocator),
		client_name = LOCAL_SIGNER_CLIENT,
		secret = secret != "" ? strings.clone_to_cstring(secret, context.temp_allocator) : nil,
	}
}

@(private)
local_signer_config_wipe :: proc(config: ^marmot.Local_Signer_Config) {
	if config.secret != nil {mem.zero_slice(transmute([]u8)string(config.secret))}
}

// Boot, before landing: attach the saved signer to an external account.
// False when the account has no local signer record.
@(private)
local_signer_restore :: proc(client: ^marmot.Client, account: string) -> bool {
	text, found := vault_get(local_signer_key(account))
	if !found {return false}
	defer {mem.zero_slice(transmute([]u8)text); delete(text)}
	record: Local_Signer_Record
	defer {mem.zero_slice(transmute([]u8)record.secret)
		delete(record.path); delete(record.name); delete(record.secret)}
	// A record that doesn't parse leaves the account unattached; its status
	// line then says the signer is unavailable.
	if json.unmarshal(transmute([]u8)text, &record) != nil {return true}
	config := local_signer_config(record.path, record.secret)
	defer local_signer_config_wipe(&config)
	if marmot.local_signer_register(
		   client,
		   &config,
		   strings.clone_to_cstring(account, context.temp_allocator),
	   ) !=
	   .OK {return true}
	append(
		&local_signer_accounts,
		Local_Signer_Account{account = strings.clone(account), name = strings.clone(record.name)},
	)
	return true
}

// Sign-in worker, after login: what boot needs to attach the signer again.
@(private)
local_signer_save :: proc(account, path, name, secret: string) -> bool {
	text, err := json.marshal(
		Local_Signer_Record{path = path, name = name, secret = secret},
		allocator = context.temp_allocator,
	)
	if err != nil {return false}
	defer mem.zero_slice(text)
	return vault_set(local_signer_key(account), string(text)) == .None
}

// Account worker, once the account left this device.
@(private)
local_signer_remove :: proc(account: string) -> bool {
	return vault_remove(local_signer_key(account)) == .None
}

// UI thread: a sign-in landed, or the account left this device.
@(private)
local_signer_adopt :: proc(account, name: string) {
	if local_signer_find(account) != nil {return}
	append(
		&local_signer_accounts,
		Local_Signer_Account{account = strings.clone(account), name = strings.clone(name)},
	)
}
@(private)
local_signer_forget :: proc(account: string) {
	for item, i in local_signer_accounts {
		if item.account != account {continue}
		delete(item.account); delete(item.name)
		ordered_remove(&local_signer_accounts, i)
		return
	}
}

// Sign-in worker: the error for a failed signer step, built here because
// last_error is thread-local. Signer refusals get copy; anything else keeps
// the runtime's text for the error report.
@(private)
local_signer_error :: proc(status: marmot.Status, name: string) -> string {
	label := local_signer_label(name)
	#partial switch status {
	case .EXTERNAL_SIGNER_REJECTED:
		return fmt.aprintf(tr("Couldn't sign in with %s. Allow White Noise there and try again."), label)
	case .EXTERNAL_SIGNER_UNAVAILABLE:
		return fmt.aprintf(tr("Couldn't reach %s. Unlock it and try again."), label)
	}
	return marmot.last_error()
}

// The menu's option, shown once a probe found a signer.
@(private)
login_local_option :: proc() {
	if !local_signer_found {return}
	if nendo.box(nendo.id("LoginLocalSigner"))(
	{width = nendo.grow(max = 560), direction = .Column, align = {x = .Center}, gap = 6},
	) {
		login_big_button(
			"LoginLocal",
			local_signer_name != "" ? fmt.tprintf(tr("Use your %s account"), local_signer_name) : tr("Use the signer on this computer"),
			true,
		)
		nendo.text(
			fmt.tprintf(
				tr("Your key stays in %s, and White Noise asks it to sign."),
				local_signer_label(local_signer_name),
			),
			{font = FONT_BODY, size = 13, color = TEXT_DIM, align = .Center},
		)
	}
}

// The card while a local signer sign-in runs.
@(private)
login_local_progress :: proc(job: ^Auth_Job) {
	label := local_signer_label(job.local_name)
	approval := local_step(job) == .Approval
	nendo.text(
		approval ? fmt.tprintf(tr("Waiting for approval in %s"), label) : tr("Signing you in"),
		{font = FONT_BODY, size = 15, color = TEXT_DIM},
	)
	busy_bar("LoginBusy")
	nendo.text(
		approval ? fmt.tprintf(tr("Allow White Noise in %s. Choose to always allow it, so it doesn't ask again for every message."), label) : tr("Checking your key with the relays. This takes a few seconds."),
		{font = FONT_BODY, size = 12, color = TEXT_DIM, align = .Center},
	)
	if approval {login_big_button("LoginCancel", tr("Cancel"), false)}
}
