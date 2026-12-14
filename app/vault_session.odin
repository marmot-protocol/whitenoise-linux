package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:text/edit"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// Only the frame loop accepts actions. Once requested, it renders the lock
// screen instead of dispatching any further work against the old client.
@(private)
lock_now :: proc(ui: ^Ui_State) {
	ui.lock_requested = true
	ui.pal_open = false
	// Unlocking returns to where you locked: the open chat, or the inbox.
	delete(relock_chat)
	relock_chat = ""
	if ui.selected >= 0 && ui.selected < len(ui.chats) {
		relock_chat = strings.clone(ui.chats[ui.selected].group_id)
	}
	// This environment belongs to startup automation, not reauthentication.
	os.unset_env("WN_VAULT_PW")
}

// The chat open when the vault was locked, reopened after unlock.
@(private)
relock_chat: string

// Hidden windows skip the frame; see splash_frame.
@(private)
lock_wait_frame :: proc() {
	anim_tick(rl.GetFrameTime())
	if !rl.IsWindowVisible() {
		return
	}
	nendo.set_dimensions({f32(rl.GetScreenWidth()) / UI_ZOOM, f32(rl.GetScreenHeight()) / UI_ZOOM})
	nendo.begin()
	if nendo.box(nendo.id("LockScreen"))(
	{
		width = nendo.grow(),
		height = nendo.grow(),
		direction = .Column,
		align = {x = .Center, y = .Center},
		gap = 16,
		color = BG,
	},
	) {
		nendo.text(tr("Locking…"), {font = FONT_TITLE, size = 28, color = TEXT})
		nendo.text(
			tr("Closing connections and clearing this session."),
			{font = FONT_BODY, size = 15, color = TEXT_DIM},
		)
		busy_bar("LockBusy")
	}
	commands := nendo.end(rl.GetFrameTime())
	rl.BeginDrawing()
	rl.BeginMode2D(rl.Camera2D{zoom = UI_ZOOM})
	render_nendo(commands)
	rl.EndMode2D()
	rl.EndDrawing()
}

@(private = "file")
Session_Stop :: struct {
	client: ^marmot.Client,
	ui:     ^Ui_State,
	live:   ^Live,
}

@(private = "file")
session_stop_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	job := (^Session_Stop)(t.data)
	client, ui, live := job.client, job.ui, job.live
	oota_cancel()
	socks5_stop(ui)
	local_timing_bind(nil)
	nip46_cancel_all()
	marmot.local_signer_cancel_all()
	account_deletes_finish(ui)
	if client != nil {marmot.client_shutdown(client)}
	account_wipes_finish(ui)
	if ui.lock_requested {vault_relock()}
	mem.zero_slice(transmute([]u8)ui.stt.draft)
	stt_stop(ui)
	tts_stop(ui)
	translation_stop(ui)
	translation_clear(ui)
	web_disconnect()
	xdc_stop()
	xdc_session_clear()
	save_settings(ui)
	settings_stop(ui)
	backup_stop(ui)
	auth_stop()
	stage_files_stop()
	account_jobs_stop()
	devices_stop(ui)
	activation_stop(ui)
	offline_clear(ui)
	stop_gimg_worker()
	stop_pic_worker()
	profile_load_stop(ui)
	photo_crop_stop()
	contact_import_stop(ui)
	retention_stop()
	voice_cancel()
	for worker in send_threads {thread.join(worker); thread.destroy(worker)}
	delete(send_threads); send_threads = {}
	pdf_flips_stop()
	gemoji_stop()
	clipboard_copy_stop()
	timeline_stop()
	members_stop()
	member_list_stop()
	contacts_stop()
	fetch_stop()
	group_files_stop()
	export_stop(ui)
	search_stop()
	people_search_stop(ui)
	if live.refresh != nil {chat_list_free(live.refresh); free(live.refresh); live.refresh = nil}
	// These owners publish textures on the render thread; join only here.
	if ui.gif_job != nil && ui.gif_job.worker != nil {thread.join(ui.gif_job.worker)}
	for p in ui.pending {if p.gif != nil {thread.join(p.gif.worker)}}
	for job in media_jobs {if job.worker != nil {thread.join(job.worker)}}
	for job in sticker_jobs {if job.worker != nil {thread.join(job.worker)}}
	live_stop(live)
	if client != nil {
		if live.events_worker != nil {
			thread.join(live.events_worker); thread.destroy(live.events_worker)
			marmot.events_subscription_free(live.events_sub)
		}
		nip46_stop()
		marmot.client_free(client)
	}
	local_signer_stop()
	vault_lock()
}

@(private)
session_stop :: proc(ui: ^Ui_State, client: ^marmot.Client, live: ^Live) {
	// Detach the preview on the frame thread before joining pixel-only jobs.
	contact_nickname_close(ui)
	contact_edit_close(ui)
	contact_store_stop()
	close_link_prompt(ui)
	photo_cancel(ui)
	location_cancel(ui)
	if auth_job != nil {
		rl.UnloadTexture(auth_job.starter_preview)
		auth_job.starter_preview = {}
	}
	job := Session_Stop{client, ui, live}
	worker := thread.create(session_stop_worker)
	worker.data = &job
	thread.start(worker)
	if ui.lock_requested {
		stop_done := false
		for dev_resume() {
			if !stop_done && thread.is_done(worker) {
				thread.join(worker)
				stop_done = true
			}
			if stop_done {
				emoji_save_advance(ui, .Discard)
				if ui.emoji_save == nil || ui.emoji_save.phase == .Done {break}
			}
			// Consume close events, but do not destroy the window until every
			// client borrower has joined. The gate observes close afterwards.
			rl.WindowShouldClose()
			// Without a present to pace it, a hidden window polls at 4 Hz.
			if !rl.IsWindowVisible() {rl.Wait(IDLE_REFRESH_MS)}
			lock_wait_frame()
		}
		dev_begin_cleanup()
	}
	thread.join(worker)
	thread.destroy(worker)
	g_client = nil
	g_ui = nil
	login_pair_clear(ui)
	for change in live.dirty_groups {delete(change.group); delete(change.account)}
	delete(live.dirty_groups); live.dirty_groups = {}
	for account in live.dirty_devices {delete(account)}
	delete(live.dirty_devices)
	live.dirty_devices = {}
	forward_stop(ui)
	sticker_stop()
	emoji_sets_stop(ui)
	gif_stop(ui)
	media_stop()
}

// Byte editors own their buffers. Wipe their full capacity, including text
// deleted from the field, before detaching the old Ui_State from the gate.
@(private)
editor_forget :: proc(ui: ^Ui_State) {
	for stack in ([][dynamic]^edit.Undo_State{ui.ed.undo, ui.ed.redo}) {
		for item in stack {
			#no_bounds_check {mem.zero_slice(item.text[:item.len])}
		}
	}
	edit.destroy(&ui.ed)
	ui.ed = {}
	edit.init(&ui.ed, context.allocator, context.allocator)
	ui.ed.set_clipboard = clip_set
	ui.ed.get_clipboard = clip_get
	ui.ed_view = {}
	ui.ed_target = nil
}

@(private)
lock_scrub_ui :: proc(ui: ^Ui_State) {
	undo_clear(ui)
	notes_clear(ui)
	notes_probes_free(&ui.notes_probes)
	if ui.photo.pending {rl.DiscardFileDialogResult()}
	contact_nickname_close(ui)
	contact_edit_close(ui)
	message_details_clear(ui)
	photo_cancel(ui)
	login_pair_clear(ui)
	editor_forget(ui)
	nc_members_clear(ui)
	session_buffer_forget(&ui.nc_description)
	session_string_forget(&ui.nc_created.id)
	ui.nc_created = {}
	keys_forget(ui)
	group_relays_clear(ui)
	close_export(ui)
	backup_close(ui)
	vault_pw_close(ui)
	for &box in ui.vault_pw {session_buffer_forget(&box)}
	for &box in ui.poll_inputs {session_buffer_forget(&box)}
	delete(ui.poll_inputs); ui.poll_inputs = {}
	for &box in ui.theme_fields {session_buffer_forget(&box)}
	delete(ui.theme_fields); ui.theme_fields = {}
	session_strings_forget(&ui.filter_previews)
	// These fields are owning editors; borrowed labels and preferences are
	// deliberately not traversed or destroyed.
	session_buffer_forget(&ui.socks5_input)
	session_buffer_forget(&ui.socks5_username)
	session_buffer_forget(&ui.socks5_password)
	folder_editor_reset_members(ui)
	session_buffer_forget(&ui.folder_description)
	session_buffer_forget(&ui.folder_include_search)
	session_buffer_forget(&ui.timestamp.input)
	for buffer in ([]^[dynamic]u8{&ui.sticker_input, &ui.sticker_name, &ui.name_input, &ui.about_input, &ui.nip05_input, &ui.lud16_input, &ui.relay_input, &ui.compose, &ui.invite_input, &ui.rename_input, &ui.desc_input, &ui.ov_input, &ui.fwd_filter, &ui.poll_question, &ui.gs_input, &ui.picker_filter, &ui.sidebar_filter, &ui.nick_input, &ui.folder_input, &ui.folder_search, &ui.folder_color_input, &ui.search_input, &ui.settings_search, &ui.backup_pw, &ui.emoji_name, &ui.kp_input, &ui.inbox_input, &ui.fetch_input, &ui.client_input, &ui.export_pw, &ui.nc_member, &ui.nc_name, &ui.pal_input, &ui.login_input}) {
		session_buffer_forget(buffer)
	}
	for key, text in ui.drafts {mem.zero_slice(transmute([]u8)text); delete(key); delete(text)}
	delete(ui.drafts); ui.drafts = {}
	for key, text in ui.nicknames {delete(key); delete(text)}
	delete(ui.nicknames); ui.nicknames = {}
	for file in ui.staged {mem.zero_slice(file.data)}
	for _, files in ui.staged_drafts {for file in files {mem.zero_slice(file.data)}}
	mem.zero_slice(ui.backup_blob); delete(ui.backup_blob); ui.backup_blob = nil
	mem.zero_slice(ui.gemoji_pic.data); pic_draft_free(&ui.gemoji_pic)
	mem.zero_slice(ui.nc_pic.data); pic_draft_free(&ui.nc_pic)
	mem.zero_slice(pending_blob); delete(pending_blob); pending_blob = nil
	for text in ([]^string{&pending_save.group, &pending_save.msg_id, &pending_save.name, &pending_save_account}) {session_string_forget(text)}
	pending_save = {}
	profile_load_reset(ui)
	if ui.qr_tex != nil {rl.UnloadTexture(ui.qr_tex^); free(ui.qr_tex); ui.qr_tex = nil}
	session_contact_forget(&ui.profile_contact)
	for &contact in ui.contacts {session_contact_forget(&contact)}
	delete(ui.contacts); ui.contacts = {}
	for &member in ui.members {
		for text in ([]^string{&member.id_hex, &member.npub, &member.name, &member.pic_url}) {session_string_forget(text)}
	}
	delete(ui.members); ui.members = {}
	for hit in ui.gs_hits {mem.zero_slice(transmute([]u8)hit.snippet); gs_free_hit(hit)}
	delete(ui.gs_hits); ui.gs_hits = {}
	gs_layout_free(&ui.gs_layout)
	ui.gs_result = 0
	ui.gs_sender_match, ui.gs_sender_explicit = .Matched, false
	for chat in ui.gs_chats {chat_free(chat)}
	delete(ui.gs_chats); ui.gs_chats = {}
	ui.gs_catalog_revision = nil
	for id in ui.gs_senders {delete(id)}
	delete(ui.gs_senders); ui.gs_senders = {}
	session_string_forget(&ui.gs_flash_id)
	ui.gs_flash_until = 0
	ui.gs_filters_open = false
	for buffer in ([]^[dynamic]u8{&ui.gs_sender_input, &ui.gs_since, &ui.gs_until}) {session_buffer_forget(buffer)}
	for text in ([]^string{&ui.gs_group, &ui.gs_sender, &ui.gs_cursor_id, &ui.gs_cursor_group, &ui.gs_error, &ui.gs_account}) {session_string_forget(text)}
	ui.gs_more, ui.gs_loading, ui.gs_append, ui.gs_resume, ui.gs_jump_pending =
		false, false, false, false, false
	ui.gs_attachment, ui.gs_picker, ui.gs_cursor_at = 0, 0, 0
	for hit in ui.mi_hits {mem.zero_slice(transmute([]u8)hit.snippet); mi_free_hit(hit)}
	delete(ui.mi_hits); ui.mi_hits = {}
	for version in ui.hist_versions {
		mem.zero_slice(transmute([]u8)version.text)
		delete(version.at); delete(version.text); blocks_free(version.blocks)
	}
	delete(ui.hist_versions); ui.hist_versions = {}
	for list in ([]^[dynamic]Account_Row_Ui{&ui.accounts, &ui.signed_out_accounts}) {
		for &account in list^ {
			for text in ([]^string{&account.id_hex, &account.name, &account.npub, &account.pic_url}) {session_string_forget(text)}
		}
		delete(list^); list^ = {}
	}
	session_strings_forget(&ui.sticker_recent)
	for item in ui.stickers {mem.zero_slice(transmute([]u8)item.label); sticker_item_free(item)}
	delete(ui.stickers); ui.stickers = {}
	for item in ui.sticker_preview {mem.zero_slice(transmute([]u8)item.label); sticker_item_free(item)}
	delete(ui.sticker_preview); ui.sticker_preview = {}
	for pack in ui.sticker_packs {sticker_pack_free(pack)}
	delete(ui.sticker_packs); ui.sticker_packs = {}
	sticker_pack_free(ui.sticker_pack); ui.sticker_pack = {}
	for pack in ui.sticker_unmoved {sticker_pack_free(pack)}
	delete(ui.sticker_unmoved); ui.sticker_unmoved = {}
	sticker_ref_free(ui.sticker_selected); ui.sticker_selected = {}
	session_string_forget(&ui.sticker_account)
	ui.sticker_loaded = false
	event_data_close(&ui.event_data)
	quick_react_clear(ui)
	session_string_forget(&ui.quick_react_visible)
	session_string_forget(&ui.quick_react_visible_group)
	clear_edit_target(ui)
	clear_reply(ui)
	jump_clear(ui)
	session_string_forget(&ui.gs_flash_id)
	session_string_forget(&ui.gs_flash_group)
	for text in ([]^string{&ui.account_ref, &ui.raw_json, &ui.sel_copy, &ui.group_desc, &ui.debug_json, &ui.debug_text, &ui.kp_own_json, &ui.kp_peer_json}) {session_string_forget(text)}
	for &pending in ui.pending {
		mem.zero_slice(transmute([]u8)pending.body)
		for attachment in pending.atts {mem.zero_slice(attachment.data)}
		free_pending(&pending)
	}
	delete(ui.pending); ui.pending = {}
	for done in sends_done {
		delete(done.err)
		for id in done.ids {delete(id)}
		delete(done.ids)
	}
	delete(sends_done); sends_done = {}
}

@(private)
session_buffer_forget :: proc(buffer: ^[dynamic]u8) {
	mem.zero_slice(raw_data(buffer^)[:cap(buffer^)])
	delete(buffer^)
	buffer^ = {}
}

@(private)
session_string_forget :: proc(text: ^string) {
	mem.zero_slice(transmute([]u8)text^)
	delete(text^)
	text^ = ""
}

@(private)
session_strings_forget :: proc(items: ^[dynamic]string) {
	for &text in items^ {session_string_forget(&text)}
	delete(items^)
	items^ = {}
}

@(private = "file")
session_contact_forget :: proc(contact: ^Contact_Ui) {
	for text in ([]^string{&contact.id_hex, &contact.name, &contact.pic_url, &contact.npub}) {session_string_forget(text)}
	for &group in contact.groups {
		session_string_forget(&group.id)
		session_string_forget(&group.title)
	}
	delete(contact.groups)
	contact^ = {}
}

@(private = "file")
xdc_session_clear :: proc() {
	for text in ([]^string{&xdc.session, &xdc.group_id, &xdc.self_addr, &xdc.self_name, &xdc.token}) {session_string_forget(text)}
	for items in ([]^[dynamic]string{&xdc.updates, &xdc.outbox, &xdc.staging, &xdc.pending}) {session_strings_forget(items)}
	xdc.view = nil
	xdc.serving = false
	xdc.port = 0
}

@(private)
session_textures_clear :: proc(textures: ^map[string]^rl.Texture2D) {
	for key, texture in textures^ {
		if texture != nil {
			forget_avatar(texture)
			rl.UnloadTexture(texture^)
			free(texture)
		}
		delete(key)
	}
	clear(textures)
}

@(private)
session_media_clear :: proc() {
	for key, view in video_views {
		if view != nil {video_view_free(view)}
		delete(key.key)
	}
	for _, view in stl_views {if view != nil {stl_view_free(view)}}
	for _, view in pdf_views {
		if view != nil {mem.zero_slice(view.data); mem.zero_slice(view.pix); pdf_view_free(view)}
	}
	for _, view in tor_views {if view != nil {tor_view_free(view)}}
	for _, view in gcode_views {if view != nil {gcode_view_free(view)}}
	for _, view in arc_views {if view != nil {session_arc_free(view)}}
	for _, view in txt_views {if view != nil {txt_view_free(view)}}
	for _, view in code_views {if view != nil {mem.zero_slice(transmute([]u8)view.src); code_view_free(view)}}
	for _, view in ttf_views {if view != nil {ttf_view_free(view)}}
	for _, view in nes_views {if view != nil {mem.zero_slice(view.rom); delete(view.rom); free(view)}}
	for _, view in xdc_views {
		if view == nil {continue}
		session_arc_free(view.arc)
		delete(view.name)
		if view.has_icon {rl.UnloadTexture(view.icon)}
		free(view)
	}
	clear(&video_views); clear(&stl_views); clear(&pdf_views); clear(&tor_views)
	clear(&gcode_views); clear(&arc_views); clear(&txt_views); clear(&code_views)
	clear(&ttf_views); clear(&nes_views); clear(&xdc_views)
	session_textures_clear(&media_textures)
	session_textures_clear(&original_textures)
	session_textures_clear(&remote_emoji_tex)
	for code, set in remote_emoji_sets {delete(code); delete(set)}
	clear(&remote_emoji_sets)
	session_textures_clear(&picker_pack_icons)
	profile_session_clear()
	clear(&blob_sizes)
	orbit_hover, orbit_drag = nil, nil
	geo_hover, geo_drag, geo_action = "", "", .None
	video_hover = nil
	video_full_hover = {}
	pdf_flip_hover = nil
	pdf_full_hover = {}
	arc_hover = {}
	arc_more_hover = nil
	tor_open_hover, tor_magnet_hover, tor_hash_hover = nil, nil, nil
	model_hover, code_hover = {}, {}
	img_hover = {}
	xdc_hover = {}
	nes_hover = {}
	stt_hover = {}
	att_hover = {}
	mention_hover, link_hover, img_link_hover, profile_card_hover = "", "", "", ""
	link_hover_policy = {}
	reaction_peek_hover = {}
	img_link_cells = nil
	md_code_hover = ""
}

@(private = "file")
session_arc_free :: proc(view: ^Arc_View) {
	if view.nes != nil {
		mem.zero_slice(view.nes.rom)
		delete(view.nes.rom); free(view.nes)
	}
	mem.zero_slice(view.data)
	arc_view_free(view)
}
