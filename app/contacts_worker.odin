package main

import marmot "../marmot"
import "core:strings"
import "core:thread"

// Contacts load on a worker. ui.contacts keeps the previous list until a
// read lands, and one read runs at a time: a request made while it runs
// starts another when it lands.
@(private)
Contacts_Work :: struct {
	worker:   ^thread.Thread,
	client:   ^marmot.Client,
	account:  string,
	chats:    []Common_Group, // the rail's chats when the read started
	contacts: [dynamic]Contact_Ui,
	ok:       bool,
}

@(private)
contacts_job: ^Contacts_Work
@(private = "file")
contacts_again: bool
// A contact to select once its row lands, when its profile is still shown.
@(private = "file")
contacts_select: string

@(private)
contacts_load :: proc(ui: ^Ui_State, client: ^marmot.Client, select := "") {
	if select != "" {
		delete(contacts_select)
		contacts_select = strings.clone(select)
	}
	if contacts_job != nil {
		contacts_again = true
		return
	}
	if client == nil || ui.account_ref == "" {return}
	job := new(Contacts_Work)
	job.client = client
	job.account = strings.clone(ui.account_ref)
	job.chats = make([]Common_Group, len(ui.chats))
	for chat, i in ui.chats {
		job.chats[i] = {strings.clone(chat.group_id), strings.clone(chat.title), 0}
	}
	job.worker = thread.create(contacts_worker)
	job.worker.data = job
	contacts_job = job
	thread.start(job.worker)
}

@(private = "file")
contacts_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	defer free_all(context.temp_allocator)
	job := (^Contacts_Work)(t.data)
	job.ok = contacts_read(job.client, job.account, job.chats, &job.contacts)
}

@(private)
contacts_drain :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	job := contacts_job
	if job == nil || !thread.is_done(job.worker) {return}
	contacts_job = nil
	defer contacts_free(job)
	if job.account == ui.account_ref {contacts_apply(ui, client, job)}
	if contacts_again {
		contacts_again = false
		contacts_load(ui, client)
	} else {
		// Nothing later can bring the row in.
		delete(contacts_select)
		contacts_select = ""
	}
}

@(private = "file")
contacts_apply :: proc(ui: ^Ui_State, client: ^marmot.Client, job: ^Contacts_Work) {
	if !job.ok {
		set_status(ui, strings.clone(tr("Couldn't load your contacts. Please try again.")), .Error)
		return
	}
	contacts_replace(ui, &job.contacts, client)
	for contact, i in ui.contacts {
		// Queues a kind-0 refresh for a contact this session hasn't seen.
		_ = profile_info(client, contact.id_hex)
		if contacts_select != "" && contact.id_hex == contacts_select {
			if ui.profile_contact.id_hex == contacts_select {
				ui.selected_contact = i
				reset_profile_view(ui)
			}
			delete(contacts_select)
			contacts_select = ""
		}
	}
}

// Swaps in a freshly read contact list, keeping the selected contact
// selected by id, since its index can move.
@(private)
contacts_replace :: proc(
	ui: ^Ui_State,
	fresh: ^[dynamic]Contact_Ui,
	client: ^marmot.Client = nil,
) {
	selected := ""
	if ui.selected_contact >= 0 && ui.selected_contact < len(ui.contacts) {
		selected = ui.contacts[ui.selected_contact].id_hex
	}
	old := ui.contacts
	ui.contacts, fresh^ = fresh^, {}
	ui.selected_contact = -1
	if selected != "" {
		for contact, i in ui.contacts {
			if contact.id_hex == selected {ui.selected_contact = i; break}
		}
	}
	nc_contacts_free(&old)
	gs_contacts_published(ui, client)
}

@(private)
gs_contacts_published :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !ui.gs_open {return}
	for contact in ui.contacts {gs_add_sender(ui, contact.id_hex)}
	gs_recheck_sender(ui, client)
}

// Joins a running read. Runs at session stop, before the client is freed.
@(private)
contacts_stop :: proc() {
	if contacts_job != nil {
		contacts_free(contacts_job)
		contacts_job = nil
	}
	contacts_again = false
	delete(contacts_select)
	contacts_select = ""
}

@(private = "file")
contacts_free :: proc(job: ^Contacts_Work) {
	thread.join(job.worker)
	thread.destroy(job.worker)
	for chat in job.chats {delete(chat.id); delete(chat.title)}
	delete(job.chats)
	nc_contacts_free(&job.contacts)
	delete(job.account)
	free(job)
}
