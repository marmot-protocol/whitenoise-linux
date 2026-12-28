package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// Sign in as the account a signer daemon on this computer holds (nostrd,
// Amber Desktop), over its NIP-5F socket. The key never reaches White
// Noise; the signer asks its user before it signs for us.
//
//   login menu ─► probe every 5 s ─► "Use your Amber account"
//   click ─► worker: log in at the signer (it asks which account)
//            worker: login (signs relay lists and a key package) ─► land
//   boot ─► register each saved account (no signer contact)
//   account leaves ─► disconnect, so the signer forgets the login
//
// The socket is NOSTR_SIGNER_SOCKET, else ~/.local/share/nostr/signer.sock.
// The vault keeps local-signer:<hex> = {"path","name"} for each account, so
// boot can attach the signer again, and local-signer-secret:<path>, the
// secret a signer such as Amber issued White Noise. One secret covers every
// account White Noise logs in to at that signer.

@(private = "file")
Local_Signer_Record :: struct {
	path, name: string,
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
// local_signer_path, and its display name.
@(private)
local_signer_found: bool
@(private)
local_signer_path: string
@(private)
local_signer_name: string

@(private = "file")
Probe :: struct {
	path, name: string,
	found:      bool,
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

@(private = "file")
LOCAL_SIGNER_SECRET_KEY :: "local-signer-secret:%s"

@(private = "file")
local_signer_secret_key :: proc(path: string) -> string {
	return fmt.tprintf(LOCAL_SIGNER_SECRET_KEY, path)
}

// The secret the signer at path issued White Noise, "" when it issued none.
// The caller erases and frees it.
@(private)
local_signer_secret :: proc(path: string) -> string {
	secret, _ := vault_get(local_signer_secret_key(path))
	return secret
}

@(private)
local_signer_secret_save :: proc(path, secret: string) -> bool {
	key := fmt.aprintf(LOCAL_SIGNER_SECRET_KEY, path)
	defer delete(key)
	return vault_set(key, secret) == .None
}

@(private)
local_signer_secret_issued :: proc "c" (path, secret: cstring) {
	context = runtime.default_context()
	context.allocator = reload_allocator()
	if !local_signer_secret_save(string(path), string(secret)) {
		fmt.eprintln("local signer: couldn't save the issued secret")
	}
}

// Where a local signer listens.
@(private = "file")
local_signer_socket :: proc() -> string {
	when ODIN_OS == .Windows {
		return ""
	} else {
		if socket := os.get_env("NOSTR_SIGNER_SOCKET", context.temp_allocator); socket != "" {
			return strings.clone(socket)
		}
		home := os.get_env("HOME", context.temp_allocator)
		if home == "" {return ""}
		return strings.concatenate({home, "/.local/share/nostr/signer.sock"})
	}
}

// The signer's name in copy: "nostrd", "Amber", or "your signer".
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
	if marmot.local_signer_probe(
		   strings.clone_to_cstring(job.path, context.temp_allocator),
		   &name,
	   ) !=
	   .OK {return}
	job.found = true
	job.name = strings.clone(string(name))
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
	path := local_signer_socket()
	if path == "" {return}
	probe_job = {
		path = path,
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
		client_name = SIGNER_CLIENT_NAME,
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
	defer delete(text)
	record: Local_Signer_Record
	defer {delete(record.path); delete(record.name)}
	// A record that doesn't parse leaves the account unattached; its status
	// line then says the signer is unavailable.
	if json.unmarshal(transmute([]u8)text, &record) != nil {return true}
	secret := local_signer_secret(record.path)
	defer {mem.zero_slice(transmute([]u8)secret); delete(secret)}
	config := local_signer_config(record.path, secret)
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
local_signer_save :: proc(account, path, name: string) -> bool {
	text, err := json.marshal(
		Local_Signer_Record{path = path, name = name},
		allocator = context.temp_allocator,
	)
	if err != nil {return false}
	return vault_set(local_signer_key(account), string(text)) == .None
}

// Account worker, once the account left this device: log White Noise out
// of it at the signer, then drop the record. The secret stays for the
// signer's other accounts.
@(private)
local_signer_remove :: proc(account: string) -> bool {
	key := local_signer_key(account)
	text, found := vault_get(key)
	if !found {return true}
	defer delete(text)
	record: Local_Signer_Record
	defer {delete(record.path); delete(record.name)}
	if json.unmarshal(transmute([]u8)text, &record) == nil {
		secret := local_signer_secret(record.path)
		defer {mem.zero_slice(transmute([]u8)secret); delete(secret)}
		config := local_signer_config(record.path, secret)
		defer local_signer_config_wipe(&config)
		// Never prompts and gives up after 2 s. A signer that is down keeps
		// the login until its user removes it there.
		marmot.local_signer_disconnect(
			&config,
			strings.clone_to_cstring(account, context.temp_allocator),
		)
	}
	return vault_remove(key) == .None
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
		return fmt.aprintf(
			tr("Couldn't sign in with %s. Allow White Noise there and try again."),
			label,
		)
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
	stage := auth_stage(job)
	approval := stage == .Approve_Local
	heading := tr("Signing you in")
	if approval {heading = fmt.tprintf(tr("Waiting for approval in %s"), label)}
	if stage == .Save_Signer {heading = tr("Saving your signer on this device")}
	nendo.text(heading, {font = FONT_BODY, size = 15, color = TEXT_DIM})
	steps := [?]string{N_("Choose an account"), N_("Sign in"), N_("Save signer")}
	loading_stages("LoginLocalSteps", approval ? 0 : stage == .Save_Signer ? 2 : 1, steps[:])
	if approval {
		nendo.text(
			fmt.tprintf(
				tr(
					"Allow White Noise in %s. Choose to always allow it, so it doesn't ask again for every message.",
				),
				label,
			),
			{font = FONT_BODY, size = 12, color = TEXT_DIM, align = .Center},
		)
	}
	if approval {login_big_button("LoginCancel", tr("Cancel"), false)}
}
