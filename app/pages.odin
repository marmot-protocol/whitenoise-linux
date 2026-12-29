package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

handle_pages :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	left_released := rl.IsMouseButtonReleased(.LEFT) || forced_release
	archive_visible := archive_rows_visible(ui)
	validate_archive_press(ui, client, archive_visible)
	defer if left_released && ui.archive_press.action != .None {archive_press_clear(ui)}

	page_frame_cleanup(ui)
	if ui.sticker_open {handle_sticker_panel(ui); return}

	if client == nil || ui.account_ref == "" || ui.add_account_open {
		return
	}
	if ui.page == .Settings && mention_hover != "" && mouse_released() {
		handle_mention_click(ui, client)
		return
	}

	handle_profile_text(ui)
	if handle_theme_capture(ui, client) {return}
	if ui.qr_open {handle_qr_modal(ui); return}

	if ui.page == .Contacts && !ui.new_chat_open {
		if handle_contact_nickname(ui) {return}
		if handle_contact_edit(ui) {return}
	}
	handle_page_search(ui)

	if ui.page == .Settings {handle_settings_page(ui, client); return}
	if ui.page == .Profile {
		profile_fields(ui, client)
		if ui.page != .Profile {return}
	}

	same_poll := archive_visible && handle_archive_press(ui, left_released)
	if !mouse_released() {return}

	if handle_rail_release(ui, client) {return}
	if handle_page_navigation(ui, client) {return}
	if handle_archive_release(ui, client, archive_visible, same_poll) {return}
	if ui.page == .Profile {handle_profile(ui, client)}
	handle_contacts_release(ui, client)
}

@(private = "file")
validate_archive_press :: proc(ui: ^Ui_State, client: ^marmot.Client, archive_visible: bool) {
	if ui.archive_press.action != .None {
		// A skipped input frame means another surface captured the gesture.
		if !archive_visible ||
		   client == nil ||
		   ui.account_ref == "" ||
		   ui.add_account_open ||
		   ui.sticker_open ||
		   ui.qr_open ||
		   drag_moved ||
		   anim_frame - ui.archive_press.frame > 1 {
			archive_press_clear(ui)
		} else {
			ui.archive_press.frame = anim_frame
		}
	}
}

@(private = "file")
page_frame_cleanup :: proc(ui: ^Ui_State) {
	// Wipe private keys off their page without disarming other settings actions.
	if ui.page != .Settings ||
	   ((ui.settings_section != .Account || settings_index(ui)) &&
			   (ui.keys_nsec != "" ||
					   ui.keys_nsec_show ||
					   ui.keys_npub_show ||
					   keys_reveal_frames > 0)) {
		keys_forget(ui)
	}
	if ui.settings_profile_return &&
	   (ui.page != .Profile || (!ui.profile.editing && !ui.profile_edit_wait)) {
		ui.settings_profile_return = false
	}
}

@(private = "file")
handle_profile_text :: proc(ui: ^Ui_State) {
	if ui.page == .Profile &&
	   ui.profile.editing &&
	   !ui.new_chat_open &&
	   !profile_text_pending(ui) {
		#partial switch ui.focus {
		case .Name, .About, .Nip05, .Lud16:
			edit_text(ui, active_buf(ui), ui.focus == .About)
		}
	}
}

@(private = "file")
handle_theme_capture :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	// The theme editor and the theme-share picker are raised from
	// Settings, so their capture lives here rather than in handle_chat,
	// which only runs on the Chats page.
	if ui.theme_edit {
		if ui.page == .Settings && !ui.new_chat_open {edit_text(ui, active_buf(ui))}
		handle_theme_edit(ui)
		return true
	}
	if ui.fwd_open && ui.fwd_kind == .Theme {
		handle_forward(ui, client)
		return true
	}
	return false
}

@(private = "file")
handle_qr_modal :: proc(ui: ^Ui_State) {
	if clicked("QrClose") ||
	   rl.IsKeyPressed(.ESCAPE) ||
	   (mouse_released() && !nendo.pointer_over(nendo.id("QrModal"))) {
		ui.qr_open = false
	}
}

@(private = "file")
handle_page_search :: proc(ui: ^Ui_State) {
	// Contacts search stays in the rail; Archive owns its search in the
	// main page. Handle both before the mouse gate so typing lands every frame.
	if (ui.page == .Contacts || ui.page == .Archived) && !ui.new_chat_open {
		if field_mouse(ui, &ui.sidebar_filter, "FilterBox") {
			ui.focus = .Filter
		}
		if ui.focus == .Filter {
			edit_text(ui, &ui.sidebar_filter)
			if rl.IsKeyPressed(.ESCAPE) {
				clear(&ui.sidebar_filter)
				ui.focus = .Compose
			}
		}
	}
}

@(private = "file")
handle_settings_page :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.lang_open || ui.shortcuts_open || ui.export_open {
		handle_settings(ui, client) // open modals capture Esc every frame
		return
	}
	settings_fields(ui)
	if ui.settings_section == .Folders && handle_folder_board(ui) {return}
	if !settings_escape(ui) {handle_settings(ui, client)}
}

@(private = "file")
handle_archive_press :: proc(ui: ^Ui_State, left_released: bool) -> (same_poll: bool) {
	if !mouse_pressed() {return false}
	if left_released {
		archive_press_clear(ui)
		if point, ok := rl.GetCoalescedLeftClick(); ok {
			return nendo.pointer().position == transmute(nendo.Vector2)point / UI_ZOOM
		}
		return false
	}
	if forced_press || nendo.pointer().state == .Pressed_This_Frame {
		archive_press_clear(ui)
		if !drag_moved {
			if action, index := archive_action_at_pointer(ui); action != .None {
				ui.archive_press = {strings.clone(ui.archived[index].group_id), action, anim_frame}
			}
		}
	}
	return false
}

@(private = "file")
handle_rail_release :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if clicked("FilterClear") {
		clear(&ui.sidebar_filter)
		refresh_filter_hits(client, ui)
		ui.focus = .Filter
		return true
	}
	if clicked("RailAvatar") {
		ui.accounts_open = true
		return true
	}

	if ui.page == .Chats {
		if clicked("ChatListShowAll") {
			inbox_select_folder(ui, client, "")
			return true
		}
		for name, i in ui.prefs.folders {
			if !nendo.pointer_over(nendo.id("FolderPill", u32(i))) {continue}
			inbox_select_folder(ui, client, name == ui.chat_folder ? "" : name)
			return true
		}
	}
	return false
}

@(private = "file")
handle_page_navigation :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	for page in Page {
		if !nendo.pointer_over(nendo.id("Nav", u32(page))) {continue}
		if ui.page == .Contacts && page != .Contacts {contact_nickname_close(ui)}
		if page == .Settings && ui.page != .Settings {
			settings_enter(ui, client)
			ui.settings_scroll_pending = false // restore the workspace's saved scroll
			return true
		}
		if ui.page == page {
			reselect_page(ui)
			return true
		}
		settings_theme_preview_reset(ui)
		if ui.page == .Settings && ui.settings_section == .Account {keys_forget(ui)}
		clear(&ui.sidebar_filter)
		clear(&ui.filter_hits)
		ui.focus = .Compose
		ui.settings_profile_return = false
		ui.page = page
		#partial switch page {
		case .Contacts:
			contacts_load(ui, client)
		case .Archived:
			load_archived(client, ui)
		case .Profile:
			load_profile(client, ui)
		}
		return true
	}
	return false
}

@(private = "file")
reselect_page :: proc(ui: ^Ui_State) {
	if single_pane() {
		if ui.page == .Chats {
			if !phone_detail(ui) {
				inbox_cursor_clear(ui)
				for name in tab_scroll_ids(.Chats) {
					if name == "" {continue}
					if data := nendo.scroll(nendo.id(name)); data.found {data.position^ = {}}
				}
				scroll_residual = {}
				fling_vel = {}
			} else {
				if ui.new_chat_open {close_new_chat(ui)}
				phone_back_action(ui)
			}
		} else if ui.page == .Contacts {
			reset_profile_view(ui)
			ui.selected_contact = -1
			contact_nickname_check(ui)
		}
	} else if ui.page == .Chats && rail_narrow(ui) {
		toggle_rail(ui)
	}
}

@(private = "file")
handle_archive_release :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	archive_visible: bool,
	same_poll: bool,
) -> bool {
	if ui.page == .Archived {
		if clicked("ArchiveBack") {
			clear(&ui.sidebar_filter)
			ui.focus = .Compose
			ui.page = .Chats
			return true
		}
		if clicked("ArchiveClearSearch") {
			clear(&ui.sidebar_filter)
			ui.focus = .Filter
			return true
		}
	}
	if archive_visible && (same_poll || ui.archive_press.action != .None) {
		action, index := archive_action_at_pointer(ui)
		if action == .None {return true}
		if !same_poll &&
		   (action != ui.archive_press.action ||
				   ui.archived[index].group_id != ui.archive_press.group_id) {return true}
		switch action {
		case .Restore:
			start_archive_job(ui, client, ui.archived[index].group_id, .Restore_Chat)
		case .Delete_Local_Copy:
			ask_delete_local_copy(ui, ui.archived[index])
		case .Open:
			select_archived_chat(ui, client, index, from_folder = ui.page == .Chats)
		case .None:
		}
		return true
	}
	return false
}

@(private = "file")
handle_contacts_release :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.page == .Contacts {
		if clicked("ContactsManage") {ui.contact_tools_open = !ui.contact_tools_open; return}
		if clicked("ContactsAddNpub") {
			if hex := contact_query_hex(ui); hex != "" {add_contact(ui, client, hex)}
			return
		}
		if clicked("NoContactsNewChat") {
			clear(&ui.sidebar_filter)
			clear(&ui.filter_hits)
			ui.page = .Chats
			open_new_chat(ui, client)
			return
		}
		if clicked("ContactsImportBtn") || clicked("NoContactsImport") {
			if ui.contact_import != nil || ui.picking_contacts {return}
			ui.picking_contacts = true
			set_status(ui, tr("Choose a contacts CSV or JSON export to import."), .Info)
			rl.OpenFileDialog(false)
			return
		}
		if clicked("ContactsCsvBtn") {
			export_contacts(ui, .Csv)
			return
		}
		if clicked("ContactsJsonBtn") {
			export_contacts(ui, .Json)
			return
		}
		if clicked("ContactsClearSearch") {
			clear(&ui.sidebar_filter)
			ui.focus = .Filter
			return
		}
		if clicked("ContactsShowList") {
			toggle_rail(ui)
			return
		}
		for contact, i in ui.contacts {
			if nendo.pointer_over(nendo.id("ContactRow", u32(i))) {
				reset_profile_view(ui)
				ui.selected_contact = i
				probe_key_package(ui, client, contact.id_hex)
				load_contact_relays(ui, client, contact.id_hex)
				contact_nickname_close(ui)
				ui.focus = .Compose
				return
			}
		}
		handle_contact_detail_release(ui, client)
	}
}

@(private = "file")
handle_contact_detail_release :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if contact, found := shown_contact(ui); found {
		if clicked("StartChatBtn") {
			start_dm(ui, client, contact)
			return
		}
		if clicked("CopyNpubBtn") && len(contact.npub) > 0 {
			copy_text(ui, contact.npub, tr("npub copied"))
			return
		}
		if clicked("ContactScanCard") && len(contact.npub) > 0 {
			show_contact_qr(ui, contact)
			return
		}
		if clicked("RemoveContactBtn") {
			confirm_ask(ui, .Remove_Contact, contact.id_hex, contact_label(ui, contact))
			return
		}
		if clicked("BlockBtn") {
			// Unblocking restores what block hid, so it goes through
			// without asking; blocking is the destructive direction.
			if ui.blocked[contact.id_hex] {
				unblock_account(ui, contact.id_hex)
			} else {
				confirm_ask(ui, .Block, contact.id_hex, contact_label(ui, contact))
			}
			return
		}
	}
}

// Unblocking restores what block hid: their messages show inline again
// and in rail previews, and a DM with them gets its composer back.
@(private)
unblock_account :: proc(ui: ^Ui_State, hex: string) {
	key, _ := delete_key(&ui.blocked, hex)
	delete(key)
	save_settings(ui)
	chat_list_request(ui)
}

@(private)
shown_contact :: proc(ui: ^Ui_State) -> (Contact_Ui, bool) {
	if ui.selected_contact >= 0 {
		if ui.selected_contact >= len(ui.contacts) {return {}, false}
		return ui.contacts[ui.selected_contact], true
	}
	return ui.profile_contact, len(ui.profile_contact.id_hex) > 0
}

@(private)
view_peer_profile :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	ui.peer_open = false
	contact_nickname_close(ui)
	if ui.peer_hex == ui.account_ref && len(ui.account_ref) > 0 {
		ui.page = .Profile
		load_profile(client, ui)
		return
	}
	ui.page = .Contacts
	ui.selected_contact = -1
	for contact, i in ui.contacts {
		if contact.id_hex == ui.peer_hex {ui.selected_contact = i; break}
	}
	reset_profile_view(ui)
	if ui.selected_contact < 0 {
		ui.profile_contact = {
			id_hex  = strings.clone(ui.peer_hex),
			name    = strings.clone(ui.peer_name),
			pic_url = strings.clone(ui.peer_pic),
			npub    = strings.clone(ui.peer_npub),
		}
		account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
		for chat in ui.chats {
			members: ^marmot.Group_Member_Record_List
			group := strings.clone_to_cstring(chat.group_id, context.temp_allocator)
			if marmot.group_members(client, account, group, &members) != .OK {continue}
			if members == nil {continue}
			for member in members.items[:members.len] {
				if member.member_id_hex != nil && string(member.member_id_hex) == ui.peer_hex {
					append(
						&ui.profile_contact.groups,
						Common_Group {
							strings.clone(chat.group_id),
							strings.clone(chat.title),
							len(members.items[:members.len]),
						},
					)
					break
				}
			}
			marmot.app_group_member_record_list_free(members)
		}
	}
	probe_key_package(ui, client, ui.peer_hex)
	load_contact_relays(ui, client, ui.peer_hex)
	ui.focus = .Compose
}

@(private)
reset_profile_view :: proc(ui: ^Ui_State) {
	contact_edit_close(ui)
	for group in ui.profile_contact.groups {delete(group.id); delete(group.title)}
	delete(ui.profile_contact.groups)
	for field in ([]^string{&ui.profile_contact.id_hex, &ui.profile_contact.name, &ui.profile_contact.pic_url, &ui.profile_contact.npub}) {delete(field^)}
	ui.profile_contact = {}
}

@(private)
add_contact :: proc(ui: ^Ui_State, client: ^marmot.Client, hex: string) {
	if hex == "" || hex == ui.account_ref || contact_saved(ui, hex) {return}
	job := account_job_new(ui, client, .Follow); if job == nil {return}
	job.target = strings.clone(hex)
	account_job_start(job)
}

// Unfollow a contact without changing shared group memberships.
remove_contact :: proc(ui: ^Ui_State, client: ^marmot.Client, hex: string) {
	job := account_job_new(ui, client, .Unfollow); if job == nil {return}
	job.target = strings.clone(hex); account_job_start(job)
}

@(private)
contact_nickname_close :: proc(ui: ^Ui_State) {
	if ui.focus == .ContactNick {
		ui.focus = .Compose
		text_field_live = false
		touch_field = {}
	}
	if ui.contact_nick_peer == "" {return}
	if text_drag == &ui.contact_nick_input {text_drag = nil}
	if ui.ed_target == &ui.contact_nick_input {editor_forget(ui)}
	session_buffer_forget(&ui.contact_nick_input)
	delete(ui.contact_nick_peer)
	delete(ui.contact_nick_owner)
	ui.contact_nick_owner = ""
	ui.contact_nick_peer = ""
	ui.contact_nick_press = {}
	ui.contact_nick_hits = {}
}

@(private)
contact_nickname_check :: proc(ui: ^Ui_State) {
	if ui.contact_nick_peer == "" && ui.focus != .ContactNick {return}
	contact, found := shown_contact(ui)
	if ui.page != .Contacts ||
	   !found ||
	   ui.contact_nick_owner != ui.account_ref ||
	   ui.contact_nick_peer != contact.id_hex {
		contact_nickname_close(ui)
	}
}

// Sample against the visible layout before scrolling or reflow can move either button.
@(private)
contact_nickname_sample_click :: proc(ui: ^Ui_State) {
	hits := &ui.contact_nick_hits
	hits^ = {}
	if ui.page != .Contacts || ui.contact_nick_peer == "" {return}
	down := mouse_pressed()
	up := rl.IsMouseButtonReleased(.LEFT) || forced_release
	if !down && !up {
		hits.over_press =
			ui.contact_nick_press.action != 0 &&
			nendo.pointer_over({id = ui.contact_nick_press.action})
		return
	}
	press, release := rl.GetLeftClickPoints()
	position := nendo.pointer().position
	actions := [2]nendo.Id{nendo.id("NickSave"), nendo.id("NickCancel")}
	if down {
		if up && !forced_press && !forced_release && !test_pointer_on {
			if _, stationary := rl.GetCoalescedLeftClick(); !stationary {return}
		}
		at := forced_press || test_pointer_on ? position : transmute(nendo.Vector2)press / UI_ZOOM
		hits.down = nendo.pointer_target_at(at, actions[:]).id
	}
	if up {
		at :=
			forced_release || test_pointer_on ? position : transmute(nendo.Vector2)release / UI_ZOOM
		hits.up = nendo.pointer_target_at(at, actions[:]).id
	}
}

@(private = "file")
handle_contact_nickname :: proc(ui: ^Ui_State) -> bool {
	contact, found := shown_contact(ui)
	if !found {return false}
	draft := &ui.contact_nick_input
	if ui.contact_nick_peer == "" &&
	   nendo.pointer_over(nendo.id("NickBox")) &&
	   ((rl.TouchActive() ? mouse_released() : mouse_pressed()) ||
			   rl.IsMouseButtonPressed(.MIDDLE)) {
		ui.contact_nick_owner = strings.clone(ui.account_ref)
		ui.contact_nick_peer = strings.clone(contact.id_hex)
		ed_set(ui, draft, ui.nicknames[contact.id_hex])
	}
	if ui.contact_nick_peer != contact.id_hex || ui.contact_nick_owner != ui.account_ref {
		return false
	}
	hits := ui.contact_nick_hits
	ui.contact_nick_hits = {}
	pressed := &ui.contact_nick_press
	left_pressed := mouse_pressed()
	released := rl.IsMouseButtonReleased(.LEFT) || forced_release
	if left_pressed {pressed^ = {hits.down, anim_frame}}
	if anim_frame - pressed.frame > 1 || drag_moved {pressed^ = {}}
	activated: u32
	if released {
		if pressed.action != 0 && hits.up == pressed.action && mouse_released() {
			activated = hits.up
		}
		pressed^ = {}
	} else if pressed.action != 0 {
		if left_pressed || hits.over_press {
			pressed.frame = anim_frame
		} else {
			pressed^ = {}
		}
	}
	if hits.down == 0 && activated == 0 && field_mouse(ui, draft, "NickBox", 12) {
		ui.focus = .ContactNick
		kb_focus = ""
	} else if ui.focus == .ContactNick &&
	   left_pressed &&
	   (hits.down != 0 || !nendo.pointer_over(nendo.id("NickBox"))) {
		ui.focus = .Compose
		touch_field = {}
		text_field_live = false
	}
	if (activated != 0 && activated == nendo.id("NickCancel").id) ||
	   ((ui.focus == .ContactNick || (ui.focus == .Compose && kb_focus == "")) &&
			   rl.IsKeyPressed(.ESCAPE)) {
		contact_nickname_close(ui)
		return true
	}
	if ui.focus == .ContactNick {edit_text(ui, draft)}
	if activated != 0 || (ui.focus == .ContactNick && rl.IsKeyPressed(.ENTER)) {
		save_nickname(ui)
		contact_nickname_close(ui)
		return true
	}
	return false
}

@(private = "file")
save_nickname :: proc(ui: ^Ui_State) {
	id := ui.contact_nick_peer
	nick := strings.trim_space(string(ui.contact_nick_input[:]))
	if nick == ui.nicknames[id] {return}
	old_key, old_value := delete_key(&ui.nicknames, id)
	delete(old_key); delete(old_value)
	if nick != "" {ui.nicknames[strings.clone(id)] = strings.clone(nick)}
	wrap_flush = true
	save_settings(ui)
}

// The runtime applies the timer only if it founds a direct conversation.
start_dm :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	contact: Contact_Ui,
	form: Maybe(Nc_Page) = nil,
) {
	job := account_job_new(ui, client, .Open_DM); if job == nil {return}
	job.target = strings.clone(contact.id_hex)
	job.retention = ui.prefs.default_retention[job.account]
	job.form, job.open_chat = form, true
	ui.peer_open = false
	account_job_start(job)
}

@(private)
profile_dirty :: proc(ui: ^Ui_State) -> bool {
	return(
		string(ui.name_input[:]) != ui.profile.name ||
		string(ui.about_input[:]) != ui.profile.about ||
		string(ui.nip05_input[:]) != ui.profile.nip05 ||
		string(ui.lud16_input[:]) != ui.profile.lud16 \
	)
}

// Both optional identifiers are addresses, not URLs. Reject spaces,
// missing labels and punctuation that cannot be a DNS host name.
@(private)
profile_addr_valid :: proc(value: string) -> bool {
	if value == "" {return true}
	at := strings.index_byte(value, '@')
	if at <= 0 || at >= len(value) - 1 {return false}
	for c in value[:at] {
		if !(c >= 'a' && c <= 'z') &&
		   !(c >= 'A' && c <= 'Z') &&
		   !(c >= '0' && c <= '9') &&
		   c != '_' &&
		   c != '-' &&
		   c != '.' &&
		   c != '+' {return false}
	}
	domain := value[at + 1:]
	if strings.index_byte(domain, '.') <= 0 {return false}
	label := 0
	for c, i in domain {
		if c == '.' {
			if label == 0 || domain[i - 1] == '-' {return false}
			label = 0
			continue
		}
		if !(c >= 'a' && c <= 'z') &&
		   !(c >= 'A' && c <= 'Z') &&
		   !(c >= '0' && c <= '9') &&
		   c != '-' {return false}
		if c == '-' && label == 0 {return false}
		label += 1
		if label > 63 {return false}
	}
	return label > 0 && domain[len(domain) - 1] != '-'
}

@(private)
profile_ready :: proc(ui: ^Ui_State) -> bool {
	return(
		(!ppic_busy || profile_pic_owner() != ui.account_ref) &&
		!profile_text_pending(ui) &&
		profile_dirty(ui) &&
		strings.trim_space(string(ui.name_input[:])) != "" &&
		profile_addr_valid(string(ui.nip05_input[:])) &&
		profile_addr_valid(string(ui.lud16_input[:])) \
	)
}

@(private)
profile_cancel :: proc(ui: ^Ui_State) {
	if profile_text_pending(ui) {
		return
	}
	if ui.profile.editing && profile_dirty(ui) {confirm_ask(ui, .Discard_Profile, ""); return}
	ui.focus = .Compose
	profile_edit_finish(ui)
}

@(private)
profile_edit_finish :: proc(ui: ^Ui_State) {
	ui.profile_edit_wait = false
	ui.profile.editing = false
	if !ui.settings_profile_return {return}
	ui.settings_profile_return = false
	if ui.page != .Profile {return}
	ui.page, ui.focus = .Settings, .Compose
	if ui.settings_search_return == .Home {
		settings_return_results(ui)
		return
	}
	ui.settings_anchor = "RowEditProfile"
	ui.settings_target_focus = "SettingsEditProfile"
	ui.settings_scroll_pending = true
}

@(private)
profile_text_pending :: proc(ui: ^Ui_State) -> bool {
	for job in account_jobs {
		if job.kind == .Profile && job.account == ui.account_ref {
			return true
		}
	}
	return false
}

@(private = "file")
profile_actions_need_scroll :: proc() -> bool {
	view := publication_view(nendo.id("ProfilePage"))
	actions := nendo.element(nendo.id("ProfileFormActions"))
	return actions.found && actions.rect.height > view.height
}

// Only the explicit button publishes public kind-0 data.
publish_profile :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !ui.profile.editing {return}
	if len(strings.trim_space(string(ui.name_input[:]))) == 0 {
		ui.focus = .Name
		scroll_into_view(nendo.id("ProfilePage"), nendo.id("NameBox"))
		ui.banner_seen = ""
		set_status(ui, tr("A display name is required."), .Error)
		return
	}
	if !profile_ready(ui) {
		return
	}
	if !ui.profile.disclosure_seen {
		ui.focus = .Profile_Disclosure
		reveal_publication(ui, nendo.id("ProfilePage"), nendo.id("ProfilePublishDisclosure"))
		return
	}
	job := account_job_new(ui, client, .Profile); if job == nil {return}
	job.fields[0] = strings.clone(
		string(ui.name_input[:]),
	); job.fields[1] = strings.clone(string(ui.about_input[:])); job.fields[2] = strings.clone(string(ui.nip05_input[:])); job.fields[3] = strings.clone(string(ui.lud16_input[:]))
	account_job_start(job)
}

// Enter the edit form with drafts seeded from the loaded profile.
edit_profile_start :: proc(ui: ^Ui_State) {
	ui.focus = .Name
	if ui.profile.editing {return}
	ui.profile.editing = true
	ui.profile.disclosure_seen = false
	ed_set(ui, &ui.name_input, ui.profile.name)
	ed_set(ui, &ui.about_input, ui.profile.about)
	ed_set(ui, &ui.nip05_input, ui.profile.nip05)
	ed_set(ui, &ui.lud16_input, ui.profile.lud16)
}

@(private)
request_profile_edit :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.profile.editing || (ui.profile.loaded && !ui.profile_pending) {
		edit_profile_start(ui)
	} else {
		ui.profile_edit_wait = true
		load_profile(client, ui)
	}
}

settings_edit_profile :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if client == nil || ui.account_ref == "" {return}
	keys_forget(ui)
	ui.settings_profile_return = true
	ui.page = .Profile
	request_profile_edit(ui, client)
}

// Press-phase half of the Profile page: field focus clicks and the
// edit form's keyboard shortcuts. Runs every frame, ahead of the
// release gate that holds handle_profile back.
profile_fields :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !ui.profile.editing || profile_text_pending(ui) {
		return
	}
	if fully_in_scroll_view(nendo.id("ProfilePage"), nendo.id("ProfilePublishDisclosure")) {
		ui.profile.disclosure_seen = true
	}
	if ui.focus == .Profile_Publish && mouse_pressed() {
		ui.focus = .Name
	}
	if field_mouse(ui, &ui.name_input, "NameBox", 14) {
		ui.focus = .Name
	}
	compose_mouse(ui, &ui.about_input, .About)
	if field_mouse(ui, &ui.nip05_input, "Nip05Box", 14) {
		ui.focus = .Nip05
	}
	if field_mouse(ui, &ui.lud16_input, "Lud16Box", 14) {
		ui.focus = .Lud16
	}
	if field_mouse(ui, &ui.relay_input, "RelayBox", 14) {
		ui.focus = .Relay
	}

	if ui.focus == .Profile_Disclosure {
		switch tab_step() {
		case -1:
			ui.focus = .Lud16
			scroll_into_view(nendo.id("ProfilePage"), nendo.id("Lud16Box"))
			return
		case 1:
			if ui.profile.disclosure_seen {
				ui.focus = .Profile_Publish
				reveal_publication(ui, nendo.id("ProfilePage"), nendo.id("PublishProfileBtn"))
			} else {
				reveal_publication(
					ui,
					nendo.id("ProfilePage"),
					nendo.id("ProfilePublishDisclosure"),
				)
			}
			return
		}
	}
	fields := [?]Focus{.Name, .About, .Nip05, .Lud16, .Profile_Publish}
	boxes := [?]string{"NameBox", "ComposeBox", "Nip05Box", "Lud16Box", "ProfileFormActions"}
	if at, moved := tab_focus(fields[:], &ui.focus); moved {
		box := boxes[at]
		if ui.focus == .Profile_Publish && profile_actions_need_scroll() {
			if ui.profile.disclosure_seen {
				box = "PublishProfileBtn"
			} else {
				ui.focus = .Profile_Disclosure
				box = "ProfilePublishDisclosure"
			}
		}
		scroll_into_view(nendo.id("ProfilePage"), nendo.id(box))
		return
	}
	if rl.IsKeyPressed(.ESCAPE) {
		profile_cancel(ui)
		return
	}
	if ui.focus == .Profile_Disclosure {
		if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.SPACE) {
			reveal_publication(ui, nendo.id("ProfilePage"), nendo.id("ProfilePublishDisclosure"))
		}
		return
	}
	if ui.focus == .Profile_Publish {
		if rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.SPACE) {
			publish_profile(ui, client)
		}
		return
	}
	if rl.IsKeyPressed(.ENTER) {
		for field, i in fields {
			if ui.focus == field && field != .Lud16 {
				ui.focus = fields[i + 1]
				scroll_into_view(nendo.id("ProfilePage"), nendo.id(boxes[i + 1]))
				break
			}
		}
	}
}

@(private = "file")
open_add_account :: proc(ui: ^Ui_State) {
	ui.add_account_open = ui.account_ref != ""
	ui.login_method = .Menu
	login_clear_form(ui)
}

handle_profile :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)

	// The Profile rail (panes.odin): switch account, add one, or jump to
	// the settings sections that own the rest of an identity.
	if ui.page == .Profile {
		for account, i in ui.accounts {
			id := account.id_hex
			if nendo.pointer_over(nendo.id("PrAcct", u32(i))) {
				if id != ui.account_ref {
					switch_account(ui, client, id)
				}
				return
			}
		}
		if clicked("PrAddAccount") {
			open_add_account(ui)
			return
		}
		if clicked("PrKeys") || clicked("PrNetwork") {
			keys := clicked("PrKeys")
			ui.settings_profile_return = false
			settings_open(ui, client, keys ? .Account : .Connection)
			return
		}
	}

	if clicked("EditProfileBtn") {
		if ui.profile.editing {
			profile_cancel(ui)
		} else {
			request_profile_edit(ui, client)
		}
		return
	}
	if clicked("ProfileAccounts") {ui.accounts_open = true; return}
	if clicked("ProfileScanCard") && ui.profile.npub != "" {
		show_contact_qr(ui, Contact_Ui{npub = ui.profile.npub})
		return
	}
	if clicked("ProfileCopyNpub") && len(ui.profile.npub) > 0 {
		copy_text(ui, ui.profile.npub, tr("npub copied"))
		return
	}
	if clicked("SaveProfileCard") && ui.profile.qr != nil {
		save_profile_export(ui, .Profile)
		return
	}
	if clicked("SaveAppInvite") {
		save_profile_export(ui, .Invite)
		return
	}

	if clicked("RevealNsec") && account_local(ui) {
		nsec: cstring
		if marmot.reveal_nsec(client, account, &nsec) == .OK && nsec != nil {
			ui.profile.nsec = strings.clone(string(nsec))
			marmot.string_free(nsec)
		}
	}

	if ui.profile.editing &&
	   (clicked("ChangePicBtn") || clicked("ProfileAvatarPick")) &&
	   !ppic_busy &&
	   !profile_text_pending(ui) {
		if photo_pick_begin(ui, .Profile) {rl.OpenFileDialog(false); return}
	}

	if clicked("PublishProfileBtn") {
		publish_profile(ui, client)
	}

	if !ui.profile_pending && clicked("AddRelayBtn") {
		if strings.trim_space(string(ui.relay_input[:])) == "" {
			ui.focus = .Relay
			ui.banner_seen = ""
			set_status(ui, tr("Enter a relay URL before adding it."), .Error)
			return
		}
		if relay_list_contains(ui.profile.nip65[:], ui.relay_input[:]) {
			ui.focus = .Relay
			ui.banner_seen = ""
			set_status(ui, tr("This relay is already in your list."), .Info)
			return
		}
		relays := make([dynamic]cstring, context.temp_allocator)
		for relay in ui.profile.nip65 {
			append(&relays, strings.clone_to_cstring(relay, context.temp_allocator))
		}
		append(
			&relays,
			strings.clone_to_cstring(string(ui.relay_input[:]), context.temp_allocator),
		)
		set_relays(ui, client, relays[:])
		if ui.page != .Settings {clear(&ui.relay_input)}
		return
	}
	for relay, i in ui.profile.nip65 {
		if nendo.pointer_over(nendo.id("RelayRemove", u32(i))) {
			confirm_ask(ui, .Remove_Relay, relay, relay)
			return
		}
	}

	if clicked("SignOutBtn") {account_ask_sign_out(ui)}
	if clicked("SignOutWipeBtn") {account_ask_sign_out(ui, wipe = true)}
}

set_relays :: proc(ui: ^Ui_State, client: ^marmot.Client, relays: []cstring) {
	account_relays_start(ui, client, relays, .Outbox)
}

// Truncate an id-like string for display.
short_hex :: proc(s: string) -> string {
	if len(s) <= 12 {
		return s
	}
	return fmt.tprintf("%s...", s[:12])
}

// Register an nsec with marmot. Blocks on the relay round trip, so the
// UI calls it through the sign-in worker (workers.odin).
import_identity_blocking :: proc(
	client: ^marmot.Client,
	identity: string,
	relays := ONBOARDING_RELAYS,
) -> (
	hex: string,
	status: marmot.Status,
	detail: string,
) {
	summary: ^marmot.Account_Summary
	id := strings.clone_to_cstring(identity, context.temp_allocator)
	defer mem.zero_slice(transmute([]u8)string(id))
	status = marmot.login(
		client,
		id,
		raw_data(relays),
		uint(len(relays)),
		raw_data(relays),
		uint(len(relays)),
		nil,
		0,
		0,
		&summary,
	)
	if status != .OK {
		return "", status, marmot.last_error()
	}
	defer marmot.account_summary_free(summary)
	return strings.clone(string(summary.account_id_hex)), status, ""
}

// list: the account's chat list, read on the sign-in worker, or nil to
// request one.
finish_auth :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	hex: string,
	accounts: ^marmot.Account_Summary_List,
	setup: []Account_Setup,
	list: ^Chat_List_Work = nil,
) {
	after_login(ui, client, hex, accounts, setup, list)
	remember_account(ui, ui.account_ref)
}

// Store the account the user chose last; boot_marmot opens on it.
@(private = "file")
remember_account :: proc(ui: ^Ui_State, hex: string) {
	if ui.prefs.last_account == hex {
		return
	}
	delete(ui.prefs.last_account)
	ui.prefs.last_account = strings.clone(hex)
	ui.settings_dirty = true
}

// WN_TEST_CREATE confirms the generated name and lands before the first frame.
do_create_identity :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	job := new(Auth_Job)
	defer auth_job_free(job)
	job.client = client
	prepare_starter(job)
	if job.err == "" {create_starter(job)}
	if job.err != "" {
		ui.login_error = strings.clone(job.err)
		return
	}
	auth_read_accounts(job)
	finish_starter(ui, job)
}

@(private)
accounts_adopt :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	accounts: ^marmot.Account_Summary_List,
	setup: []Account_Setup = nil,
) {
	revision := ui.accounts_revision + 1
	ui.accounts_revision = revision
	cleared_unlinked := false
	if accounts != nil {
		for summary in accounts.items[:accounts.len] {
			hex := string(summary.account_id_hex)
			if hex == "" {continue}
			if summary.signed_out && summary.unlinked {
				devices_mark_unlinked(ui, hex, string(summary.label))
				continue
			}
			// MDK can omit unreadable records and report stopped workers when
			// its worker lock is busy. Only a running replacement clears the fence.
			profile := ui.devices.profiles[hex]
			if profile == nil ||
			   !(profile.unlink_check || profile.revoked) ||
			   !summary.running ||
			   summary.signed_out {continue}
			profile.revoked, profile.unlink_check, profile.unlink_notice_seen = false, false, false
			delete(profile.unlink_label, reload_allocator()); profile.unlink_label = ""
			cleared_unlinked = true
			if ui.devices.panel_account == hex &&
			   (ui.devices.panel == .Unlinked || ui.devices.panel == .Auth_Unlinked) {
				devices_close(ui)
			}
		}
	}
	old, old_signed_out := ui.accounts, ui.signed_out_accounts
	previous := make(
		map[string]^Account_Row_Ui,
		len(old) + len(old_signed_out),
		context.temp_allocator,
	)
	for &row in old {previous[row.id_hex] = &row}
	for &row in old_signed_out {previous[row.id_hex] = &row}
	ui.accounts, ui.signed_out_accounts = {}, {}
	if accounts != nil {
		for summary, index in accounts.items[:accounts.len] {
			if setup != nil && setup[index] != .Complete {continue}
			hex := string(summary.account_id_hex)
			if hex == "" {continue}
			// A signed-out account with its key in the vault can sign back in
			// from the list. A remote signer reconnects from the sign-in card.
			if summary.signed_out &&
			   (summary.unlinked || !summary.local_signing || summary.external_signing) {continue}
			if device := ui.devices.profiles[hex];
			   device != nil && (device.revoked || device.unlink_check) {continue}
			row: Account_Row_Ui
			if prev, ok := previous[hex]; ok {
				row, prev^ = prev^, {}
			} else {
				if !summary.signed_out {restore_starter_pic(ui, client, hex)}
				row.id_hex = strings.clone(hex)
				row.name = strings.clone(profile_label(client, hex))
				row.pic_url = strings.clone(profile_info(client, hex).pic_url)
				npub: cstring
				if marmot.npub(client, summary.account_id_hex, &npub) == .OK && npub != nil {
					row.npub = strings.clone(string(npub))
					marmot.string_free(npub)
				}
			}
			row.local, row.external = summary.local_signing, summary.external_signing
			append(summary.signed_out ? &ui.signed_out_accounts : &ui.accounts, row)
		}
	}
	for row in old {account_row_free(row)}
	for row in old_signed_out {account_row_free(row)}
	delete(old); delete(old_signed_out)
	devices_seed(ui)
	if cleared_unlinked &&
	   ui.account_ref == "" &&
	   auth_job == nil &&
	   !accounts_have_tombstones(ui) {
		ui.accounts_open = len(ui.accounts) != 0
	}
}

@(private)
account_revoked :: proc(ui: ^Ui_State, account: string) -> bool {
	profile := ui.devices.profiles[account]
	return profile != nil && profile.revoked
}

@(private)
account_signed_in :: proc(ui: ^Ui_State, account: string) -> bool {
	if account == "" {return false}
	if profile := ui.devices.profiles[account];
	   profile != nil && (profile.revoked || profile.unlink_check) {return false}
	for row in ui.accounts {if row.id_hex == account {return true}}
	return false
}

@(private)
accounts_have_tombstones :: proc(ui: ^Ui_State) -> bool {
	for _, profile in ui.devices.profiles {if profile.revoked || profile.unlink_check {return true}}
	return false
}

@(private)
account_signed_out :: proc(ui: ^Ui_State, account: string) -> bool {
	for row in ui.signed_out_accounts {if row.id_hex == account {return true}}
	return false
}

@(private)
account_row_free :: proc(row: Account_Row_Ui) {
	delete(row.id_hex); delete(row.name); delete(row.pic_url); delete(row.npub)
}

@(private)
account_departed :: proc(ui: ^Ui_State, client: ^marmot.Client, account: string) {
	if account == "" {return}
	activation_departed(ui, account)
	active := ui.account_ref == account
	if ui.prefs.last_account == account {remember_account(ui, "")}
	for row, i in ui.accounts {
		if row.id_hex != account {continue}
		account_row_free(row)
		ordered_remove(&ui.accounts, i)
		ui.accounts_revision += 1
		break
	}
	devices_seed(ui)
	if !active {return}
	confirm_close(ui)
	account_workspace_clear(ui)
	delete(ui.account_ref); ui.account_ref = ""
	devices_select(ui)
	gs_check_account(ui)
	ui.page = .Chats
	ui.add_account_open = false
	ui.accounts_open = len(ui.accounts) != 0 && auth_job == nil && !accounts_have_tombstones(ui)
}

// Land on the signed-in profile selected by boot or authentication.
after_login :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	active: string,
	accounts: ^marmot.Account_Summary_List,
	setup: []Account_Setup,
	list: ^Chat_List_Work = nil,
) {
	// Discard the empty-pool snapshot taken while account setup was running.
	ui.health_ok = false
	health_refresh(ui, client)
	if ui.location_open {geo_picker_close(ui)}
	poll_close(ui)
	keys_forget(ui); close_export(ui)
	profile_load_reset(ui)
	kp_rows_free(&ui.kp_list); ui.kp_fetched = false
	delete(ui.kp_own_json); ui.kp_own_json = ""
	timing_start := time.tick_now()
	defer local_timing_end(.account_load, timing_start)
	clear(&ui.login_input)
	ui.login_method = .Menu
	ui.login_error = ""

	if accounts != nil {
		accounts_adopt(ui, client, accounts, setup)
		account_land(ui, active, list)
	}
	ui.add_account_open = false
	ui.settings_profile_return = false
	if ui.page == .Profile || ui.page == .Settings {load_profile(client, ui)}
}

@(private = "file")
account_land :: proc(ui: ^Ui_State, active: string, list: ^Chat_List_Work) {
	if account_signed_in(ui, active) {
		finish_account_switch(ui, active, list)
		ui.accounts_open = false
	} else if ui.account_ref == "" {
		ui.accounts_open = len(ui.accounts) != 0 && !accounts_have_tombstones(ui)
	}
}

@(private)
handle_peer_modal :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if rl.IsKeyPressed(.ESCAPE) {
		ui.peer_open = false
		return
	}
	if !mouse_released() {return}
	if (clicked("PeerCopyNpub") || clicked("PeerCopyNpubKey")) && len(ui.peer_npub) > 0 {
		copy_text(ui, ui.peer_npub, tr("npub copied"))
		return
	}
	if clicked("PeerViewProfile") {
		view_peer_profile(ui, client)
		return
	}
	if clicked("PeerAddContact") {add_contact(ui, client, ui.peer_hex); return}
	if clicked("PeerMessage") && ui.peer_hex != ui.account_ref {
		start_dm(
			ui,
			client,
			Contact_Ui{id_hex = ui.peer_hex, name = ui.peer_name, npub = ui.peer_npub},
		)
		return
	}
	if clicked("PeerClose") || !nendo.pointer_over(nendo.id("PeerModal")) {
		ui.peer_open = false
	}
}

@(private)
handle_accounts :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if rl.IsKeyPressed(.ESCAPE) {ui.accounts_open = false; return}
	if !mouse_released() {return}
	for row, i in ui.accounts {
		if !nendo.pointer_over(nendo.id("AccountRow", u32(i))) {continue}
		ui.accounts_open = false
		if row.id_hex != ui.account_ref {switch_account(ui, client, row.id_hex)}
		return
	}
	// The modal stays open so the row can show the sign-in running;
	// landing on the account closes it.
	for row, i in ui.signed_out_accounts {
		if !nendo.pointer_over(nendo.id("AccountRow", u32(len(ui.accounts) + i))) {continue}
		if account_signing_in() == nil {
			account_job_start(account_job_new(ui, client, .Sign_In, row.id_hex))
		}
		return
	}
	if single_pane() {
		if clicked("SignOutBtn") {account_ask_sign_out(ui); return}
		if clicked("SignOutWipeBtn") {account_ask_sign_out(ui, wipe = true); return}
	}
	if clicked("AddAccountBtn") {
		ui.accounts_open = false
		open_add_account(ui)
		return
	}
	if clicked("AcctClose") ||
	   clicked("AcctCloseBtn") ||
	   !nendo.pointer_over(nendo.id("AccountsModal")) {
		ui.accounts_open = false
	}
}

// Activate another already-stored account and reload everything.
switch_account :: proc(ui: ^Ui_State, client: ^marmot.Client, account_id: string) -> bool {
	if !account_signed_in(ui, account_id) {return false}
	job := account_job_new(ui, client, .Switch, account_id)
	if job == nil {return false}
	account_job_start(job)
	return true
}

// Lands on account_id with the chat list its worker read, so the rail
// never shows another account's rows or an empty frame. A nil list asks
// drain_live for one.
@(private)
finish_account_switch :: proc(ui: ^Ui_State, account_id: string, list: ^Chat_List_Work) {
	if profile := ui.devices.profiles[account_id];
	   profile != nil && (profile.revoked || profile.unlink_check) {return}
	selected := strings.clone(account_id)
	account_workspace_clear(ui)
	delete(ui.account_ref)
	ui.account_ref = selected
	devices_select(ui)
	devices_refresh_reads(ui)
	remember_account(ui, selected)
	gs_check_account(ui)
	if list != nil {chat_list_apply(ui, list)} else {chat_list_request(ui)}
}

@(private = "file")
account_workspace_clear :: proc(ui: ^Ui_State) {
	contact_nickname_close(ui)
	contact_edit_close(ui)
	contact_store_select("")
	event_data_close(&ui.event_data)
	if ui.location_open {geo_picker_close(ui)}
	poll_close(ui)
	close_group_info(ui)
	if account_revoked(ui, ui.account_ref) {
		staged_files_free(ui.staged)
		ui.staged = {}
	} else if ui.account_ref != "" && ui.selected >= 0 && ui.selected < len(ui.chats) {
		stash_draft(ui)
		stash_staged(ui)
	}
	timeline_retire()
	timeline_cache_clear()
	append(&retired_messages, ..ui.messages[:]); clear(&ui.messages)
	messages_rebind(ui); sel_clear(ui)
	delete(ui.timeline_error); ui.timeline_error = ""
	ui.timeline_loading, ui.timeline_paging = false, false
	ui.tl_has_more, ui.tl_has_after = false, false
	thread_clear(ui)
	chat_list_revision += 1
	notes_clear(ui)
	notes_probes_free(&ui.notes_probes)
	ui.notes_open_pending = false
	archive_press_clear(ui)
	if ui.toast_archive.group != "" {ui.toast_until = 0}
	undo_clear(ui)
	chats_replace(&ui.chats, {}); chats_replace(&ui.archived, {})
	clear(&ui.rail_rows)
	inbox_cursor_clear(ui)
	chat_members_free(&ui.chat_members)
	chat_members_free(&ui.archive_members)
	ui.chat_folder_reads, ui.archive_folder_reads = {}, {}
	ui.chat_list_stale, ui.chat_list_pending = false, false
	members_clear(ui)
	ui.selected, ui.row_menu, ui.member_menu, ui.selected_contact = -1, -1, -1, -1
	ui.show_members, ui.group_files_open, ui.search_open, ui.chat_head_menu =
		false, false, false, false
	close_msg_menu(ui)
	message_details_clear(ui)
	ui.hist_open, ui.raw_open, ui.enc_open = false, false, false
	ui.peer_open, ui.qr_open, ui.fwd_open, ui.picker_open, ui.sticker_open =
		false, false, false, false, false
	ui.folder_open, ui.folder_menu_open, ui.mi_open, ui.pal_open = false, false, false, false
	folder_editor_reset_members(ui)
	ui.board_drag = {}
	ui.compose_more, ui.fx_open = false, false
	ui.composer_settings_from_chat = false
	ui.settings_profile_return = false
	ui.settings_return_page = nil
	ui.settings_return_focus = .Compose
	if ui.gs_open {gs_close(ui)}
	if ui.new_chat_open {close_new_chat(ui)}
	if preview_shown {preview_close()}
	close_link_prompt(ui)
	nes_close()
	oota_cancel()
	voice_cancel(); editor_forget(ui); session_buffer_forget(&ui.compose)
	quick_react_clear(ui)
	session_string_forget(&ui.quick_react_visible)
	session_string_forget(&ui.quick_react_visible_group)
	touch_field = {}
	compose_keyboard = false
	ui.focus = .Compose
	clear_edit_target(ui)
	clear_reply(ui)
	jump_clear(ui)
	session_string_forget(&ui.gs_flash_id)
	session_string_forget(&ui.gs_flash_group)
	photo_cancel(ui)
	keys_forget(ui); close_export(ui)
	kp_rows_free(&ui.kp_list); ui.kp_fetched = false
	delete(ui.kp_own_json); ui.kp_own_json = ""

	profile_load_reset(ui)
	reset_profile_view(ui)
	clear(&ui.contacts)
}

// Capacity errors request a larger arena; other layout errors are logged.
error_handler :: proc(errorData: nendo.Error) {
	if errorData.kind == .Elements_Capacity_Exceeded ||
	   errorData.kind == .Text_Measurement_Capacity_Exceeded ||
	   errorData.kind == .Hash_Map_Capacity_Exceeded {
		layout_overflow = true
		return
	}
	if errorData.kind == .Internal_Error {
		loc := errorData.location
		fmt.eprintfln(
			"nendo: %v: %s Index %d, length %d, in %s (%s:%d).",
			errorData.kind,
			errorData.text,
			errorData.index,
			errorData.length,
			loc.procedure,
			filepath.base(loc.file_path),
			loc.line,
		)
		return
	}
	fmt.eprintfln("nendo: %v: %s", errorData.kind, errorData.text)
}

@(private = "file")
append_markdown_link :: proc(
	links: ^[dynamic]Inline_Link,
	start, end: int,
	verdict: ^marmot.Markdown_Link_Verdict,
) {
	if links == nil || start == end {return}
	link := Inline_Link {
		start = start,
		end   = end,
	}
	if verdict == nil {
		append(links, link)
		return
	}
	switch verdict.tag {
	case .INERT:
	// An empty destination also prevents the renderer from relinking the label.
	case .IN_APP:
		url := string(verdict.body.in_app.url)
		if ref := markdown_in_app_ref(url); ref.kind != .None {
			link.url = strings.clone(url)
			link.policy.in_app = true
		}
	case .EXTERNAL:
		external := &verdict.body.external
		link.url = strings.clone(string(external.url))
		if external.confirmation_reasons_len != 0 {
			host := external.display_host
			if host == nil {
				link.policy.confirm_site = strings.clone(link.url)
			} else {
				ascii, unicode := string(host.ascii), string(host.unicode)
				link.policy.confirm_site =
					ascii == unicode ? strings.clone(ascii) : fmt.aprintf("%s (%s)", ascii, unicode)
			}
		}
	}
	append(links, link)
}

// Keep font metadata beside visible text, so selection copies no markup.
extract_inlines :: proc(
	builder: ^strings.Builder,
	inlines: [^]marmot.Markdown_Inline,
	count: uint,
	fonts: ^strings.Builder = nil,
	font: u8 = FONT_BODY,
	links: ^[dynamic]Inline_Link = nil,
	timestamps: ^[dynamic]Md_Timestamp = nil,
	timestamp_row: int = -1,
	timestamp_cell: int = 0,
) {
	for i in 0 ..< count {
		node := &inlines[i]
		start := strings.builder_len(builder^)
		style := font
		switch node.tag {
		case .TEXT:
			strings.write_string(builder, string(node.body.text.content))
		case .CODE:
			strings.write_string(builder, string(node.body.code.content))
			style = FONT_MONO | TEXT_CODE | (font & TEXT_STRIKE)
		case .SOFT_BREAK, .HARD_BREAK:
			// Chat messages keep the sender's line breaks, including soft breaks.
			strings.write_rune(builder, '\n')
		case .EMPH:
			extract_inlines(
				builder,
				node.body.emph.children,
				node.body.emph.children_len,
				fonts,
				((font & TEXT_FONT_MASK) == FONT_TITLE || (font & TEXT_FONT_MASK) == FONT_BOLD_ITALIC ? FONT_BOLD_ITALIC : FONT_ITALIC) |
				(font & ~TEXT_FONT_MASK),
				links,
				timestamps,
				timestamp_row,
				timestamp_cell,
			)
			continue
		case .STRONG:
			extract_inlines(
				builder,
				node.body.strong.children,
				node.body.strong.children_len,
				fonts,
				((font & TEXT_FONT_MASK) == FONT_ITALIC || (font & TEXT_FONT_MASK) == FONT_BOLD_ITALIC ? FONT_BOLD_ITALIC : FONT_TITLE) |
				(font & ~TEXT_FONT_MASK),
				links,
				timestamps,
				timestamp_row,
				timestamp_cell,
			)
			continue
		case .STRIKETHROUGH:
			extract_inlines(
				builder,
				node.body.strikethrough.children,
				node.body.strikethrough.children_len,
				fonts,
				font | TEXT_STRIKE,
				links,
				timestamps,
				timestamp_row,
				timestamp_cell,
			)
			continue
		case .LINK:
			link := &node.body.link
			extract_inlines(
				builder,
				link.children,
				link.children_len,
				fonts,
				font,
				nil,
				timestamps,
				timestamp_row,
				timestamp_cell,
			)
			append_markdown_link(links, start, strings.builder_len(builder^), link.verdict)
			continue
		case .AUTOLINK:
			auto := &node.body.autolink
			strings.write_string(builder, string(auto.url))
			text := strings.to_string(builder^)
			lo := start
			if links != nil &&
			   start > 0 &&
			   text[start - 1] == '@' &&
			   (len(links^) == 0 || links^[len(links^) - 1].end < start) &&
			   auto.verdict.tag == .EXTERNAL &&
			   auto.verdict.body.external.confirmation_reasons_len == 0 {
				if end, ref := nostr_at(text, start - 1); ref.kind != .None && end == len(text) {
					lo -= 1
				}
			}
			append_markdown_link(links, lo, len(text), auto.verdict)
		case .MATH:
			strings.write_string(builder, string(node.body.math.content))
			style = FONT_MONO | TEXT_MATH | (font & TEXT_STRIKE)
		case .IMAGE:
			strings.write_string(builder, string(node.body.image.dest))
			append_markdown_link(links, start, strings.builder_len(builder^), nil)
		case .NOSTR_MENTION, .NOSTR_URI:
			strings.write_string(builder, string(node.body.nostr_mention.entity.bech32))
		case .TIMESTAMP:
			stamp := node.body.timestamp
			if timestamps == nil {
				strings.write_string(
					builder,
					timestamp_label(
						stamp.unix_seconds,
						stamp.style,
						time.time_to_unix(time.now()),
					),
				)
			} else {
				strings.write_string(builder, timestamp_token(stamp.unix_seconds, stamp.style))
				append(
					timestamps,
					Md_Timestamp {
						start,
						strings.builder_len(builder^),
						stamp.unix_seconds,
						stamp.style,
						timestamp_row,
						timestamp_cell,
					},
				)
			}
		}
		if fonts != nil {
			for _ in start ..< strings.builder_len(builder^) {strings.write_byte(fonts, style)}
		}
	}
}

inline_text :: proc(
	inlines: [^]marmot.Markdown_Inline,
	count: uint,
	fonts: ^string = nil,
	font: u8 = FONT_BODY,
	links: ^[dynamic]Inline_Link = nil,
	timestamps: ^[dynamic]Md_Timestamp = nil,
	timestamp_row: int = -1,
	timestamp_cell: int = 0,
) -> string {
	builder := strings.builder_make(context.temp_allocator)
	styles := strings.builder_make(context.temp_allocator)
	extract_inlines(
		&builder,
		inlines,
		count,
		fonts != nil ? &styles : nil,
		font,
		links,
		timestamps,
		timestamp_row,
		timestamp_cell,
	)
	if fonts != nil && len(strings.trim(strings.to_string(styles), "\x00")) > 0 {
		fonts^ = strings.clone(strings.to_string(styles))
	}
	return strings.clone(strings.to_string(builder))
}

// Flatten the FFI block tree into owned Md_Block_Ui rows.
convert_blocks :: proc(
	out: ^[dynamic]Md_Block_Ui,
	blocks: [^]marmot.Markdown_Block,
	count: uint,
	quoted: bool,
	gaps: []u8 = nil,
) {
	for i in 0 ..< count {
		first := len(out^)
		defer {
			if first < len(out^) && i < uint(len(gaps)) {
				out^[first].blank_lines_before = u8(
					min(u16(out^[first].blank_lines_before) + u16(gaps[i]), u16(MD_BLANK_MAX)),
				)
			}
		}
		block := &blocks[i]
		switch block.tag {
		case .PARAGRAPH:
			kind := quoted ? Md_Kind.Quote : Md_Kind.Para
			row := Md_Block_Ui {
				kind = kind,
			}
			row.text = inline_text(
				block.body.paragraph.inlines,
				block.body.paragraph.inlines_len,
				&row.fonts,
				links = &row.links,
				timestamps = &row.timestamps,
			)
			append(out, row)
		case .HEADING:
			row := Md_Block_Ui {
				kind  = .Heading,
				level = int(block.body.heading.level),
			}
			row.text = inline_text(
				block.body.heading.inlines,
				block.body.heading.inlines_len,
				&row.fonts,
				FONT_TITLE,
				&row.links,
				&row.timestamps,
			)
			append(out, row)
		case .CODE_BLOCK:
			append(
				out,
				Md_Block_Ui {
					kind = .Code,
					text = strings.clone(
						strings.trim_right(string(block.body.code_block.content), "\n"),
					),
				},
			)
			out^[len(out^) - 1].code_kinds = md_code_kinds(
				string(block.body.code_block.info),
				out^[len(out^) - 1].text,
			)
		case .BLOCK_QUOTE:
			quote := &block.body.block_quote
			convert_blocks(
				out,
				quote.blocks,
				quote.blocks_len,
				true,
				([^]u8)(quote.blank_lines_before)[:quote.blank_lines_before_len],
			)
			for &row in out^[first:] {row.quote_depth += 1}
			if first < len(out^) {out^[first].quote_starts += 1}
		case .LIST_BLOCK:
			list := &block.body.list_block
			for j in 0 ..< list.items_len {
				item := &list.items[j]
				prefix: string
				if item.has_checked {
					prefix = item.checked ? "[x] " : "[ ] "
				} else if list.kind.tag == 1 {
					prefix = fmt.tprintf(
						"%d%s ",
						list.kind.body.ordered.start + u32(j),
						string(list.kind.body.ordered.delimiter),
					)
				} else {
					prefix = "• "
				}

				// One row from the item's first paragraph; nested
				// blocks flatten after it.
				body_text: string
				fonts: string
				links: [dynamic]Inline_Link
				timestamps: [dynamic]Md_Timestamp
				body_start := uint(0)
				if item.blocks_len > 0 && item.blocks[0].tag == .PARAGRAPH {
					body_start = 1
					body_text = inline_text(
						item.blocks[0].body.paragraph.inlines,
						item.blocks[0].body.paragraph.inlines_len,
						&fonts,
						links = &links,
						timestamps = &timestamps,
					)
				}
				for &link in links {link.start += len(prefix); link.end += len(prefix)}
				for &stamp in timestamps {stamp.start += len(prefix); stamp.end += len(prefix)}
				if len(fonts) > 0 {
					body_fonts := fonts
					fonts = strings.concatenate(
						{strings.repeat("\x00", len(prefix), context.temp_allocator), body_fonts},
					)
					delete(body_fonts)
				}
				gap := j > 0 && !list.tight ? u8(1) : 0
				if item.blank_lines_before_len > 0 {gap = max(gap, item.blank_lines_before^)}
				append(
					out,
					Md_Block_Ui {
						kind = .List_Item,
						text = strings.clone(fmt.tprintf("%s%s", prefix, body_text)),
						fonts = fonts,
						links = links,
						timestamps = timestamps,
						marker_len = len(prefix),
						blank_lines_before = gap,
					},
				)
				delete(body_text)
				if item.blocks_len > body_start {
					nested_start := len(out^)
					gaps := ([^]u8)(item.blank_lines_before)[:item.blank_lines_before_len]
					convert_blocks(
						out,
						item.blocks[body_start:],
						item.blocks_len - body_start,
						quoted,
						gaps[min(int(body_start), len(gaps)):],
					)
					for &row in out^[nested_start:] {row.indent += 24}
				}
			}
		case .THEMATIC_BREAK:
			append(out, Md_Block_Ui{kind = .Rule})
		case .TABLE:
			t := &block.body.table
			timestamps: [dynamic]Md_Timestamp
			cells := make([][]string, int(t.rows_len) + 1)
			fonts := make([][]string, len(cells))
			links := make([][][dynamic]Inline_Link, len(cells))
			hdr := make([]string, int(t.header_len))
			fonts[0] = make([]string, len(hdr))
			links[0] = make([][dynamic]Inline_Link, len(hdr))
			for j in 0 ..< t.header_len {
				hdr[j] = inline_text(
					t.header[j].inlines,
					t.header[j].inlines_len,
					&fonts[0][j],
					FONT_TITLE,
					&links[0][j],
					&timestamps,
					0,
					int(j),
				)
			}
			cells[0] = hdr
			for r in 0 ..< t.rows_len {
				row := make([]string, int(t.rows[r].cells_len))
				fonts[r + 1] = make([]string, len(row))
				links[r + 1] = make([][dynamic]Inline_Link, len(row))
				for j in 0 ..< t.rows[r].cells_len {
					row[j] = inline_text(
						t.rows[r].cells[j].inlines,
						t.rows[r].cells[j].inlines_len,
						&fonts[r + 1][j],
						links = &links[r + 1][j],
						timestamps = &timestamps,
						timestamp_row = int(r) + 1,
						timestamp_cell = int(j),
					)
				}
				cells[int(r) + 1] = row
			}
			alignments := make([]marmot.Markdown_Alignment, int(t.alignments_len))
			copy(alignments, t.alignments[:t.alignments_len])
			append(
				out,
				Md_Block_Ui {
					kind = .Table,
					cells = cells,
					cell_fonts = fonts,
					cell_links = links,
					timestamps = timestamps,
					alignments = alignments,
				},
			)
		case .MATH_BLOCK:
			append(
				out,
				Md_Block_Ui {
					kind = .Math,
					text = strings.clone(string(block.body.math_block.content)),
				},
			)
		}
	}
}

// Runtime construction and start. Both do disk I/O over every
// account's stores, so boot_marmot runs them here while the UI thread
// keeps the splash moving. `ui` is read by apply_observability only;
// the UI thread leaves it alone meanwhile.
@(private = "file")
Boot_Job :: struct {
	home:          string,
	client:        ^marmot.Client,
	status:        marmot.Status,
	error:         string, // marmot's last_error is per thread
	invalid_relay: int,
}

// Each loaded library reads the environment once. The list belongs to the
// reload heap, so every unlock reuses it and a dev reload frees it.
@(private = "file")
dev_boot: struct {
	once:          sync.Once,
	relays:        []cstring,
	invalid_relay: int,
	loopback:      bool,
}

@(private = "file")
boot_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	job := (^Boot_Job)(t.data)
	sync.once_do(&dev_boot.once, proc() {
		dev_boot.relays, dev_boot.invalid_relay = boot_relay_list(
			os.get_env("WN_RELAYS", context.temp_allocator),
		)
		dev_boot.loopback = boot_relay_loopback_enabled(
			os.get_env("WN_ALLOW_LOOPBACK_RELAYS", context.temp_allocator),
		)
	})
	if dev_boot.invalid_relay != 0 {
		job.invalid_relay = dev_boot.invalid_relay
		return
	}
	relays := DEFAULT_RELAYS

	// The account signing keys land in the vault (vault_gate.odin), not
	// the platform keychain: the store is copied here and its callbacks
	// run for the client's whole life.
	store := vault_secret_store()

	// Every constructor requires a deployment. Keep White Noise's services;
	// construction copies the deployment.
	deployment: ^marmot.Deployment
	job.status = marmot.deployment_white_noise(&deployment)
	if job.status != .OK {
		job.error = marmot.last_error()
		return
	}
	defer marmot.deployment_free(deployment)
	options := marmot.Client_Options {
		client_name = "whitenoise",
		store       = &store,
	}
	when DEVICE_PLATFORM != "" {
		options.device_platform = DEVICE_PLATFORM
	}
	if dev_boot.loopback {options.relay_policy = .ALLOW_LOOPBACK}
	if dev_boot.relays != nil {
		relays = dev_boot.relays
		job.status = marmot.deployment_set_discovery_indexer_relays(
			deployment,
			raw_data(relays),
			len(relays),
		)
		if job.status != .OK {
			job.error = marmot.last_error()
			return
		}
	}
	job.status = marmot.client_new_with_configuration(
		strings.clone_to_cstring(job.home),
		raw_data(relays),
		len(relays),
		&options,
		deployment,
		&job.client,
	)
	if job.status != .OK {
		job.client = nil
		job.error = marmot.last_error()
		return
	}
	if dev_boot.relays != nil {DEFAULT_RELAYS, ONBOARDING_RELAYS = relays, relays}

	// Configure the destination before startup restores the saved consent.
	local_timing_bind(job.client)
	apply_observability(job.client)

	job.status = marmot.client_start(job.client)
	if job.status != .OK {
		job.error = marmot.last_error()
	}
	// Startup restored MDK-owned signer sessions; take handles to them.
	nip46_restore(job.client)
}

boot_marmot :: proc(home: string, ui: ^Ui_State) -> ^marmot.Client {
	timing_start := time.tick_now()
	defer local_timing_end(.runtime_init, timing_start)
	os.make_directory(home)

	job := Boot_Job {
		home = home,
	}
	worker := thread.create(boot_worker)
	worker.data = &job
	thread.start(worker)
	// A close request stays latched for the main loop to act on.
	for !thread.is_done(worker) {
		_ = rl.WindowShouldClose()
		// Without a present to pace it, a hidden window polls at 4 Hz.
		if !rl.IsWindowVisible() {rl.Wait(IDLE_REFRESH_MS)}
		splash_frame(0)
	}
	thread.join(worker)
	thread.destroy(worker)

	client := job.client
	defer delete(job.error)
	switch {
	case job.invalid_relay != 0:
		delete(ui.login_error)
		ui.login_error = fmt.aprintf(
			tr("Couldn't use WN_RELAYS entry %d. Check the relay URL and restart the app."),
			job.invalid_relay,
		)
		fmt.eprintln(ui.login_error)
		return nil
	case client == nil:
		set_status(ui, fmt.aprintf(tr("Runtime failed: %s"), job.error), .Error)
		return nil
	case job.status != .OK:
		set_status(ui, fmt.aprintf(tr("Started offline: %s"), job.error), .Info)
	case:
		set_status(ui, tr("Runtime running"), .Info)
	}

	// Same snapshot as every later account change; a second hand-rolled
	// loop here once missed the npub/pic arrays and crashed the switcher.
	// It creates avatar textures, so it stays on this thread.
	splash_frame(1)

	// Open on the account chosen last. A remote-signer account can't act
	// until its signer attaches, so boot lands on a local account and
	// nip46_tick switches over once the attach completes. A local signer
	// attached during boot, so its account opens directly.
	boot_active := ""
	accounts: ^marmot.Account_Summary_List
	if marmot.list_accounts(client, &accounts) == .OK {
		for row in accounts.items[:accounts.len] {
			if row.signed_out {
				continue
			}
			hex := string(row.account_id_hex)
			last := hex == ui.prefs.last_account
			local := (row.local_signing && !row.external_signing) || local_signer_find(hex) != nil
			if last && !local {
				if item := nip46_find(hex); item != nil {
					item.switch_requested = true
				}
			}
			if local && last {
				boot_active = strings.clone(hex, context.temp_allocator)
			}
		}
		setup := account_setup_read(client, accounts)
		accounts_adopt(ui, client, accounts, setup)
		delete(setup, reload_allocator())
		marmot.account_summary_list_free(accounts)
		// Boot reads the rail in place, behind the splash, so the last chat
		// can reopen before the first frame. Later reads run on workers.
		list: Chat_List_Work
		defer chat_list_free(&list)
		if account_signed_in(ui, boot_active) {
			list.client, list.account = client, strings.clone_to_cstring(boot_active)
			chat_list_snapshot(&list, ui)
			chat_list_read(&list)
		}
		account_land(ui, boot_active, &list)
	}
	ui.health_ok = false
	health_refresh(ui, client)

	return client
}

// Snapshot the account's chat list into UI-owned strings.
// Match Android's absent-name test after unsafe controls/formatting are
// stripped. ZWJ/ZWNJ remain meaningful in shaping and emoji sequences.
@(private)
chat_name_is_unnamed :: proc(name: string) -> bool {
	for r in name {
		if r == 0x200c || r == 0x200d {return false}
		if unicode.is_space(r) || unicode.is_control(r) {continue}
		stripped := false
		for span in ([][2]rune{{0xad, 0xad}, {0x34f, 0x34f}, {0x600, 0x605}, {0x61c, 0x61c}, {0x6dd, 0x6dd}, {0x70f, 0x70f}, {0x890, 0x891}, {0x8e2, 0x8e2}, {0x180e, 0x180e}, {0x200b, 0x200f}, {0x202a, 0x202e}, {0x2060, 0x2064}, {0x2066, 0x206f}, {0xfeff, 0xfeff}, {0xfff9, 0xfffb}, {0x110bd, 0x110bd}, {0x110cd, 0x110cd}, {0x13430, 0x13455}, {0x1bca0, 0x1bca3}, {0x1d173, 0x1d17a}, {0xe0000, 0xe007f}, {0xe0100, 0xe01ef}}) {
			if r >= span[0] && r <= span[1] {stripped = true; break}
		}
		if !stripped {return false}
	}
	return true
}

@(private)
chat_conversation_kind :: proc(
	kind: marmot.Chat_Conversation_Kind,
	name: string,
	member_count: int,
) -> marmot.Chat_Conversation_Kind {
	if kind != .UNKNOWN {return kind}
	if !chat_name_is_unnamed(name) {return .GROUP}
	// A failed/unresolved roster is not evidence of a two-member DM.
	return member_count == 2 ? .DIRECT : .GROUP
}

@(private)
chat_row_identity :: proc(
	presented: ^marmot.Presented_Chat_Row,
	account: string,
	members: map[string][]string,
) -> (
	kind: marmot.Chat_Conversation_Kind,
	peer: string,
) {
	row := &presented.row
	ids, have_members := members[string(row.group_id_hex)]
	count := -1
	if have_members {
		count = len(ids)
	} else if title := presented.presentation.title;
	   title.tag == .Unnamed_Group && title.body.unnamed_group.has_member_count {
		count = int(title.body.unnamed_group.member_count)
	}
	kind = chat_conversation_kind(row.conversation_kind, string(row.group_name), count)
	if kind != .DIRECT || row.pending_confirmation {return kind, ""}
	if have_members {
		for id in ids {if id != "" && !strings.equal_fold(id, account) {return kind, id}}
		return kind, ""
	}
	peer = string(presented.presentation.peer_id)
	if strings.equal_fold(peer, account) {peer = ""}
	return
}

@(private)
chat_row_title :: proc(
	ui: ^Ui_State,
	presented: ^marmot.Presented_Chat_Row,
	kind: marmot.Chat_Conversation_Kind,
	peer: string,
) -> string {
	presentation := &presented.presentation
	title: string
	switch presentation.title.tag {
	case .Literal:
		title = string(presentation.title.body.literal)
	case .Unnamed_Group:
		title = tr("Unnamed group")
	case .Unavailable_Conversation:
		title = tr("Unavailable conversation")
	}
	// MDK presents a DM under its peer's name; your nickname for them wins.
	if kind == .DIRECT && ui != nil {
		if nick := ui.nicknames[peer]; len(nick) > 0 {title = nick}
	}
	return title
}

// One marmot chat-list row into a UI row; shared by the rail
// (chat_list_apply) and the archive page (load_archived) so both render
// identically (avatar, time, "You:" prefix, delivery tick).
row_to_ui :: proc(
	client: ^marmot.Client,
	presented: ^marmot.Presented_Chat_Row,
	account_ref: string,
	previews: map[string]^marmot.Timeline_Page = nil,
	reading_previews: map[string]Chat_Preview = nil,
	members: map[string][]string = nil,
	activity: ^marmot.Chat_List_Row = nil,
) -> Chat_Row_Ui {
	row := &presented.row
	last_row := activity == nil ? row : activity
	last := last_row.last_message
	presentation := &presented.presentation
	kind, peer := chat_row_identity(presented, account_ref, members)
	avatar_key := string(row.group_id_hex)
	if kind == .DIRECT {
		if row.pending_confirmation &&
		   presentation.peer_id != nil {avatar_key = string(presentation.peer_id)}
		if peer != "" {avatar_key = peer}
	}
	title := chat_row_title(g_ui, presented, kind, avatar_key)
	avatar_url, image_hash: string
	switch presentation.avatar.tag {
	case .Remote_Image:
		if kind == .DIRECT || presentation.avatar_source == .Group {
			avatar_url = string(presentation.avatar.body.remote.url)
		}
	case .Encrypted_Group_Image:
		image_hash = string(presentation.avatar.body.encrypted.image.image_hash_hex)
	case .Placeholder:
	}

	preview: Chat_Preview
	mine, blocked: bool
	if last != nil {
		mine = message_is_mine(nil, last.sender, account_ref)
		blocked = !mine && last.sender != nil && g_ui != nil && g_ui.blocked[string(last.sender)]
	}
	if prepared, read := reading_previews[string(last_row.group_id_hex)]; read {
		preview = prepared
	} else {
		blocked_senders: map[string]bool
		if g_ui != nil {blocked_senders = g_ui.blocked}
		preview, _ = chat_row_preview(
			client,
			last_row,
			account_ref,
			blocked_senders,
			previews[string(last_row.group_id_hex)],
		)
	}
	if kind == .GROUP &&
	   !mine &&
	   !blocked &&
	   preview.text != "" &&
	   last != nil &&
	   last.sender != nil &&
	   record_class(last.kind, string(last.plaintext)) == .Message {
		// A group row names who sent its last message, when that is a message.
		if sender := sender_label(string(last.sender)); sender != "" {
			prefix_chat_preview(&preview, fmt.tprintf(tr("%s: %s"), sender, preview.text))
		}
	}

	tick := marmot.Delivery_State.NOT_APPLICABLE
	if last != nil {tick = last.delivery_state}

	return Chat_Row_Ui {
		group_id            = strings.clone(string(row.group_id_hex)),
		conversation_kind   = kind,
		disband             = disband_state(row),
		group_read_activity = row.conversation_kind ==
			.GROUP || strings.trim(string(row.group_name), " ") != "",
		peer_hex            = strings.clone(peer),
		title               = strings.clone(title),
		preview             = strings.clone(preview.text),
		preview_icon        = preview.icon,
		at                  = format_activity(last_row.activity_sort_at),
		activity_at         = last_row.activity_sort_at,
		unread              = row.unread_count,
		unread_mentions     = row.unread_mention_count,
		archived            = row.archived,
		pending             = row.pending_confirmation,
		departed            = row.self_membership != .MEMBER,
		reinitialized       = row.lifecycle_state == .REINITIALIZED,
		accepted            = !row.pending_confirmation && row.self_membership == .MEMBER && !row.leave_request_pending,
		stable              = row.lifecycle_state == .STABLE,
		tick                = tick,
		first_unread        = strings.clone(
			row.first_unread_message_id_hex != nil ? string(row.first_unread_message_id_hex) : "",
		),
		last_read           = strings.clone(string(row.last_read_message_id_hex)),
		avatar_url          = strings.clone(avatar_url),
		avatar_key          = strings.clone(avatar_key),
		image_hash          = strings.clone(image_hash),
		// The UI thread folds these into the chat's alert choice (chat_notify_mode).
		native_muted        = row.muted,
		has_muted_until     = row.has_muted_until_ms,
		muted_until         = row.muted_until_ms,
		last_id             = strings.clone(last != nil ? string(last.message_id_hex) : ""),
		last_kind           = last != nil ? last.kind : 0,
		last_mine           = mine,
		last_blocked        = blocked,
	}
}

@(private)
chat_facts_previous :: proc(
	rows: []Chat_Row_Ui,
	keep: Folder_Async_Facts,
) -> map[string]Folder_Async_Facts {
	if keep == {} || len(rows) == 0 {return nil}
	previous := make(map[string]Folder_Async_Facts, context.temp_allocator)
	for &row in rows {
		facts: Folder_Async_Facts
		if row.unread_mention && .Mention in keep {facts += {.Mention}}
		if row.pending_send && .Pending in keep {facts += {.Pending}}
		if facts != {} {previous[row.group_id] = facts}
	}
	return previous
}

@(private)
chat_work_row_to_ui :: proc(
	job: ^Chat_List_Work,
	row: ^marmot.Presented_Chat_Row,
	previous: map[string]Folder_Async_Facts = nil,
) -> Chat_Row_Ui {
	activity := &row.row
	if len(job.notes_rows) > 1 && job.notes_rows[0] == activity {
		for source in job.notes_rows[1:] {
			if (activity.last_message == nil && source.last_message != nil) ||
			   ((activity.last_message == nil) == (source.last_message == nil) &&
					   source.activity_sort_at > activity.activity_sort_at) {activity = source}
		}
	}
	chat := row_to_ui(
		job.client,
		row,
		string(job.account),
		job.previews,
		job.reading_previews,
		job.members,
		activity,
	)
	facts := job.folder_facts[chat.group_id] + previous[chat.group_id]
	chat.unread_mention = .Mention in facts && row.row.unread_mention_count > 0
	chat.pending_send = .Pending in facts
	return chat
}

@(private)
chat_list_apply :: proc(ui: ^Ui_State, job: ^Chat_List_Work) {
	ui.chat_list_pending = false
	// Adopt the job's member lists even on failure: the flag records that
	// they were asked for, so a failing read isn't retried every frame.
	chat_members_free(&ui.chat_members)
	ui.chat_folder_reads = folder_read_status(job)
	if job.err != "" {
		ui.notes_open_pending = false
		if job.include_archived {ui.archive_folder_reads = ui.chat_folder_reads}
		set_status(ui, fmt.aprintf(tr("Chat list failed: %s"), job.err), .Error)
		return
	}
	if job.failed_facts != {} {
		set_status(
			ui,
			strings.clone(tr("Couldn't refresh automatic folders. Please try again.")),
			.Error,
		)
	}
	rows := job.rows
	if rows == nil {return}
	notes_probes_free(&ui.notes_probes)
	ui.notes_probes, job.notes_probes = job.notes_probes, nil
	selected_group, selected_last: string
	search_only, held_media := false, false
	if ui.selected >= 0 && ui.selected < len(ui.chats) {
		selected := &ui.chats[ui.selected]
		selected_group, selected_last = selected.group_id, selected.last_id
		search_only, held_media = selected.search_only, chat_holds_media(selected^)
	}
	was_notes := len(notes_sources(ui)) > 0
	was_incomplete := ui.notes_incomplete
	notes_changed, reselect: bool
	if job.notes_complete {
		primary := len(job.notes_rows) == 0 ? "" : string(job.notes_rows[0].group_id_hex)
		selected_notes := was_notes
		for row in job.notes_rows {selected_notes ||= selected_group == string(row.group_id_hex)}
		reselect = selected_notes && selected_group != primary
		if reselect {
			park_conversation(ui)
			selected_group, search_only = "", false
		}
		notes_changed = notes_adopt(ui, job)
		ui.notes_incomplete = false
		notes_cache_archive(ui, job)
	} else {
		ui.notes_incomplete = true
		if was_notes {
			park_conversation(ui)
			selected_group, search_only = "", false
			set_status(ui, tr("Couldn't verify your notes. Please try again."), .Error)
		}
	}
	if notes_changed || was_incomplete != ui.notes_incomplete {chat_list_revision += 1}
	if job.include_archived {
		archived_apply(ui, job)
	} else if notes_changed || ui.notes_incomplete {
		#reverse for chat, i in ui.archived {
			if !notes_have_group(ui, chat.group_id) {continue}
			append(&retired_chats, chat)
			ordered_remove(&ui.archived, i)
		}
		if !ui.notes_incomplete && ui.notes_archive.group_id != "" {
			append(&ui.archived, chat_clone(ui.notes_archive))
		}
	}
	previous := chat_facts_previous(ui.chats[:], job.failed_facts)
	fresh := make([dynamic]Chat_Row_Ui, 0, int(rows.rows_len))
	selected_index := -1
	selected_archive: ^marmot.Presented_Chat_Row
	for i in 0 ..< rows.rows_len {
		row := &rows.rows[i]
		group := string(row.row.group_id_hex)
		if notes_destination(ui, group) != group {continue}
		if row.row.archived {
			if search_only &&
			   group == selected_group &&
			   (job.include_archived || group == job.open_archive) {
				selected_archive = row
			}
			continue
		}
		if ui.notes_incomplete &&
		   (notes_have_group(ui, group) ||
				   job.notes_known[group] ||
				   string(row.row.group_name) == NOTES_TITLE) {continue}
		chat := chat_work_row_to_ui(job, &rows.rows[i], previous)
		if selected_group != "" && chat.group_id == selected_group {selected_index = len(fresh)}
		append(&fresh, chat)
	}
	// A read can see an archive before the account worker delivers its result.
	if !reselect &&
	   selected_group != "" &&
	   selected_index < 0 &&
	   !search_only {park_conversation(ui)}
	if index := ui.row_menu;
	   index >= 0 &&
	   (index >= len(ui.chats) ||
			   index >= len(fresh) ||
			   fresh[index].group_id != ui.chats[index].group_id) {
		ui.row_menu = -1
	}
	ui.chat_members, job.members = job.members, nil
	chats_replace(&ui.chats, fresh, fence_reads = true)
	ui.selected = selected_index
	if reselect {
		notes_open_selected(ui, job.client)
	} else if selected_archive != nil {
		chat := chat_work_row_to_ui(job, selected_archive, previous)
		chat.search_only = true
		ui.selected = len(ui.chats)
		append(&ui.chats, chat)
	} else if search_only && selected_index < 0 {
		count := len(ui.chats)
		gs_keep_open_chat(ui, selected_group)
		if len(ui.chats) > count {ui.selected = count}
	}
	// New arrivals can be outside the timeline window after a seek.
	if ui.selected < 0 || ui.chats[ui.selected].last_id != selected_last {ui.exhausted_pin = {}}
	if ui.selected >= 0 {close_reinitialized_composer(ui)}
	if ui.notes_open_pending {
		ui.notes_open_pending = false
		if ui.page == .Chats && !notes_open_selected(ui, job.client) {
			set_status(ui, tr("Couldn't open your notes. Please try again."), .Error)
		}
	} else if ui.selected >= 0 && held_media != chat_holds_media(ui.chats[ui.selected]) {
		if job.client != nil && !chat_is_dm(ui.chats[ui.selected]) {load_members(job.client, ui)}
		load_timeline(job.client, ui, string(ui.search_input[:]))
	} else if notes_changed && (was_notes || len(notes_sources(ui)) > 0) && !reselect {
		load_timeline(job.client, ui, string(ui.search_input[:]))
	}
	ui.my_pic_url = profile_info(job.client, string(job.account)).pic_url
	queue_group_pics(ui, job.client)

	if notes_changed {gs_notes_updated(ui, job.client)}
	// Keep the rail-filter flags aligned with the fresh row set.
	refresh_filter_hits(job.client, ui)
}
