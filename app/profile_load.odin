package main

import marmot "../marmot"
import "core:strings"
import "core:thread"
import "core:time"
import rl "sdlrl"

@(private)
Profile_Load :: struct {
	worker:   ^thread.Thread,
	client:   ^marmot.Client,
	account:  cstring,
	revision: u64,
	result:   Profile_Ui,
	name_at:  time.Tick,
}

load_profile :: proc(client: ^marmot.Client, ui: ^Ui_State) {
	if !ui.profile.loaded && !ui.profile_pending {reload_profile(ui, client)}
}

reload_profile :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if client == nil || ui.account_ref == "" {return}
	ui.profile_revision += 1
	ui.profile_pending = true
}

@(private = "file")
profile_load_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	defer free_all(context.temp_allocator)
	job := (^Profile_Load)(t.data)
	job.name_at = time.tick_now()
	read_own_profile(job.client, job.account, &job.result)
}

@(private)
profile_load_drain :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.profile_edit_wait && (ui.page != .Profile || ui.add_account_open) {
		ui.profile_edit_wait, ui.settings_profile_return = false, false
	}
	if job := ui.profile_job; job != nil {
		if !thread.is_done(job.worker) {return}
		// Give an own refresh posted since drain_refresh priority over this snapshot.
		if profile_refresh_completed(ui.account_ref) {return}
		thread.join(job.worker)
		if ui.profile_pending &&
		   job.revision == ui.profile_revision &&
		   string(job.account) == ui.account_ref {
			if job.result.name != "" {
				profile_adopt_name(ui, ui.account_ref, strings.clone(job.result.name), job.name_at)
			}
			profile_load_apply(ui, &job.result)
			gs_recheck_sender(ui, client)
			ui.profile_pending = false
			if ui.profile_edit_wait {
				ui.profile_edit_wait = false
				edit_profile_start(ui)
				if ui.settings_profile_return {tab_restore = true}
			}
		}
		profile_load_free(job)
		ui.profile_job = nil
	}
	if !ui.profile_pending || client == nil || ui.account_ref == "" {return}
	job := new(Profile_Load)
	job.client = client
	job.account = strings.clone_to_cstring(ui.account_ref)
	job.revision = ui.profile_revision
	job.worker = thread.create(profile_load_worker)
	job.worker.data = job
	ui.profile_job = job
	thread.start(job.worker)
}

@(private = "file")
profile_load_apply :: proc(ui: ^Ui_State, result: ^Profile_Ui) {
	p := &ui.profile
	profile_snapshot_forget(p)
	result.nsec, result.qr = p.nsec, p.qr
	result.editing, result.disclosure_seen = p.editing, p.disclosure_seen
	p^, result^ = result^, {}
	if p.qr == nil && p.npub != "" {p.qr = qr_texture(p.npub)}
	contact_relays_update_shared(ui)
}

@(private = "file")
profile_snapshot_forget :: proc(p: ^Profile_Ui) {
	for value in ([]^string{&p.npub, &p.name, &p.about, &p.username, &p.nip05, &p.lud16}) {
		session_string_forget(value)
	}
	session_strings_forget(&p.nip65)
	session_strings_forget(&p.inbox)
}

@(private)
profile_load_reset :: proc(ui: ^Ui_State) {
	ui.profile_revision += 1
	ui.profile_pending, ui.profile_edit_wait = false, false
	p := &ui.profile
	profile_snapshot_forget(p)
	session_string_forget(&p.nsec)
	if p.qr != nil {rl.UnloadTexture(p.qr^); free(p.qr)}
	p^ = {}
}

@(private)
profile_load_stop :: proc(ui: ^Ui_State) {
	if job := ui.profile_job; job != nil {
		thread.join(job.worker)
		profile_load_free(job)
		ui.profile_job = nil
	}
	ui.profile_pending, ui.profile_edit_wait = false, false
}

@(private = "file")
profile_load_free :: proc(job: ^Profile_Load) {
	thread.destroy(job.worker)
	profile_snapshot_forget(&job.result)
	delete(job.account)
	free(job)
}
