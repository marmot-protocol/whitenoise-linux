package main

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:text/edit"
import "core:thread"
import "core:time"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

@(private)
auth_cancel :: proc(ui: ^Ui_State) -> bool {
	starter := auth_job != nil && auth_job.method == .Create
	if starter &&
	   (auth_job.starter_phase == .Create ||
			   (auth_job.starter_phase == .Result && auth_job.err == "")) {return false}
	delete(ui.login_error); ui.login_error = ""
	login_input_error = false
	if auth_job == nil {return true}
	if ui.login_method == .Menu && (starter || auth_job.method == .Local) && login_first_run(ui) {
		login_menu_return = starter ? "LoginCreate" : "LoginLocal"
	}
	if auth_job.reviewing || (starter && auth_job.starter_phase != .Prepare) {
		if starter {
			kb_focus = ""
			touch_field = {}
			editor_forget(ui)
			clear(&ui.login_input)
		}
		auth_job_free(auth_job)
		auth_job = nil
		return true
	}
	auth_job.cancelled = true
	if auth_job.setup_waiting {import_resume(auth_job, .Cancel); return true}
	// Ends the signer's prompt, or the login's pending signatures.
	if auth_job.method == .Local {marmot.local_signer_cancel_all()}
	if auth_job.session == nil {return true}
	marmot.nip46_cancel(auth_job.session)
	nip46_state_free(&auth_job.signer_state)
	auth_job.signer_state.state = strings.clone("cancelled")
	auth_job.signer_state.detail = strings.clone(tr("Finishing the cancelled connection."))
	return true
}

@(private = "file")
consent_bounds :: proc(id: nendo.Id) -> nendo.Rect {
	button, card := nendo.element(id), nendo.element(nendo.id("LoginCard"))
	if !button.found || !card.found {return {}}
	b, c := button.rect, card.rect
	x, y := max(b.x, c.x), max(b.y, c.y)
	w, h := min(b.x + b.width, c.x + c.width) - x, min(b.y + b.height, c.y + c.height) - y
	return {x * UI_ZOOM, y * UI_ZOOM, w * UI_ZOOM, h * UI_ZOOM}
}

@(private)
pointer_in_bounds :: proc(bounds: nendo.Rect, point: rl.Vector2) -> bool {
	return(
		point.x >= bounds.x &&
		point.x <= bounds.x + bounds.width &&
		point.y >= bounds.y &&
		point.y <= bounds.y + bounds.height \
	)
}

@(private = "file")
consent_clicked :: proc(job: ^$T, id: nendo.Id, state: Button_State) -> bool {
	// Events were polled before the current layout was presented.
	bounds := job.consent_rect
	job.consent_rect = state == .Enabled ? consent_bounds(id) : nendo.Rect{}
	if bounds.width <= 0 || bounds.height <= 0 || state != .Enabled {
		job.consent_pressed = false
		return false
	}
	press, release := rl.GetLeftClickPoints()
	if forced_press {
		job.consent_pressed = nendo.pointer_over(id)
	} else if rl.IsMouseButtonPressed(.LEFT) && !test_pointer_on {
		job.consent_pressed = pointer_in_bounds(bounds, press)
	}
	if !forced_release && (rl.IsMouseButtonDown(.LEFT) || !rl.IsMouseButtonReleased(.LEFT)) {
		if !rl.IsMouseButtonDown(.LEFT) && !forced_press {job.consent_pressed = false}
		return false
	}
	matched_press := job.consent_pressed
	job.consent_pressed = false
	return(
		matched_press &&
		mouse_released() &&
		(forced_release ? nendo.pointer_over(id) : pointer_in_bounds(bounds, release)) \
	)
}

@(private = "file")
handle_starter_review :: proc(ui: ^Ui_State) {
	name := strings.trim_space(string(ui.login_input[:]))
	publish := consent_clicked(
		auth_job,
		nendo.id("LoginCreatePublish"),
		name != "" ? .Enabled : .Disabled,
	)
	controls := []string{"LoginInput", "LoginBack", "LoginCreatePublish"}
	if kb_focus == "" && starter_focus() == "LoginInput" && tab_step() != 0 {
		kb_focus = "LoginInput"
	}
	key := control_keys(controls)
	if key == .Moved {
		touch_field = {}
		login_reveal_frames = 2
	}
	if clicked("LoginBack") ||
	   rl.IsKeyPressed(.ESCAPE) ||
	   (key == .Pressed && kb_focus == "LoginBack") {
		auth_cancel(ui)
		return
	}
	if name != "" && (publish || (key == .Pressed && kb_focus == "LoginCreatePublish")) {
		auth_create_start(ui, name)
		return
	}
	if field_mouse(ui, &ui.login_input, "LoginInput", 16) {
		if !rl.TouchActive() {kb_focus = "LoginInput"}
		login_reveal_frames = 2
	}
	if starter_focus() == "LoginInput" {edit_text(ui, &ui.login_input)}
}

@(private)
login_clear_form :: proc(ui: ^Ui_State) {
	if ui.ed_target == &ui.login_input {editor_forget(ui)}
	session_buffer_forget(&ui.login_input)
	delete(ui.login_error)
	ui.login_error = ""
	ui.login_scan_consent = {}
	login_show = false
	login_input_error = false
}

@(private)
login_back :: proc(ui: ^Ui_State) {
	if ui.login_scan != nil {login_scan_stop(ui); return}
	switch ui.login_method {
	case .Menu:
		ui.add_account_open = false
	case .Existing, .Create, .Local:
		ui.login_method = .Menu
	case .Import, .Bunker, .Pair:
		if login_first_run(ui) {
			kb_focus =
				ui.login_method == .Import ? "LoginImportBtn" : ui.login_method == .Bunker ? "LoginBunkerBtn" : "LoginPairBtn"
			ui.login_method = .Menu
		} else {
			ui.login_method = .Existing
		}
	}
	login_clear_form(ui)
	login_pair_clear(ui)
}

@(private = "file")
login_activated :: proc(id: string, key: Control_Key) -> bool {
	return (key == .Pressed && kb_focus == id) || clicked(id)
}

@(private)
forget_import_input :: proc(ui: ^Ui_State) {
	rl.ClearMatchingClipboard(string(ui.login_input[:]))
	editor_forget(ui)
	session_buffer_forget(&ui.login_input)
}

handle_login :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	for item, i in nip46_accounts {
		if mouse_released() &&
		   nendo.pointer_over(
			   nendo.id("SignerApproval", u32(i)),
		   ) {nip46_auth_url(ui, item.state.auth_url); return}
		if clicked(fmt.tprintf("SignerAllow%d", i)) {nip46_allow(item); return}
	}
	if ui.account_ref != "" && !ui.add_account_open {
		return
	}
	first_menu := ui.login_method == .Menu && auth_job == nil && login_first_run(ui)
	key: Control_Key
	if first_menu && !ui.socks5_login_open && !ui.picking_backup {
		order := [?]string {
			"LoginLocal",
			"LoginCreate",
			"LoginImportBtn",
			"LoginBunkerBtn",
			"LoginPairBtn",
			"LoginBackup",
			"LoginProxy",
		}
		count := 0
		for id in order {
			if !nendo.element(nendo.id(id)).found {continue}
			order[count] = id
			count += 1
		}
		key = control_keys(order[:count])
		if key == .Moved {login_reveal_frames = 2}
	}
	// Proxy setup remains available if runtime construction failed, and before
	// creating or connecting an identity.
	if login_activated("LoginProxy", key) {
		if scroll := nendo.scroll(nendo.id("LoginCard")); scroll.found {scroll.position.y = 0}
		ui.socks5_login_open = true
		return
	}
	if ui.socks5_login_open {
		if clicked("LoginProxyBack") || rl.IsKeyPressed(.ESCAPE) {
			ui.socks5_login_open = false
			ui.focus = .Compose
			if first_menu {login_menu_return = "LoginProxy"}
			return
		}
		if clicked("TgSocks5") {settings_flip(ui, client, "TgSocks5")}
		if clicked("TgSocks5Auth") {settings_flip(ui, client, "TgSocks5Auth")}
		socks5_fields(ui)
		if ui.socks5_enabled && ui.socks5_job == nil {
			if ui.focus in SOCKS5_FIELDS {edit_text(ui, active_buf(ui))}
		}
		if clicked("SaveSocks5") ||
		   (ui.focus in SOCKS5_FIELDS && rl.IsKeyPressed(.ENTER)) {save_socks5(ui)}
		return
	}
	if ui.picking_backup {return}
	if auth_job == nil &&
	   ui.backup_job == nil &&
	   ui.login_method == .Menu &&
	   login_activated("LoginBackup", key) {
		if first_menu {login_menu_return = "LoginBackup"}
		ui.picking_backup = true
		rl.OpenFileDialog(false)
		return
	}
	// Copy the raw error even if runtime construction failed.
	if ui.login_error != "" && clicked("LoginErrorCopy") {
		copy_text(ui, ui.login_error, tr("Error copied"))
		return
	}
	if client == nil {return}
	if auth_job != nil && auth_job.method == .Create {
		switch auth_job.starter_phase {
		case .Prepare:
			if rl.IsKeyPressed(.ESCAPE) {auth_cancel(ui)}
		case .Review:
			handle_starter_review(ui)
		case .Create:
		case .Result:
			if auth_job.err != "" {
				if clicked("LoginBack") || rl.IsKeyPressed(.ESCAPE) {auth_cancel(ui); return}
				visible := auth_job.consent_rect.width > 0 && auth_job.consent_rect.height > 0
				if consent_clicked(auth_job, nendo.id("LoginCreateRetry"), .Enabled) ||
				   (visible && rl.IsKeyPressed(.ENTER)) {auth_create_start(ui, auth_job.name)}
			} else if clicked("LoginCreateContinue") || rl.IsKeyPressed(.ENTER) {
				auth_create_finish(ui)
			}
		}
		return
	}
	if auth_job != nil {
		if clicked("LoginCancel") || rl.IsKeyPressed(.ESCAPE) {
			auth_cancel(ui)
			return
		}
		if auth_job.setup_waiting {
			choice := import_choice(auth_job.setup)
			order := [?]string{"ImportContinue", "ImportRetry", "LoginCancel"}
			count := 0
			for id in order {
				if !nendo.element(nendo.id(id)).found {continue}
				order[count] = id
				count += 1
			}
			action := control_keys(order[:count])
			if action == .Moved {onboard_reveal_field("LoginCard", kb_focus)}
			visible := auth_job.consent_rect.width > 0 && auth_job.consent_rect.height > 0
			if choice.command != .Blocked &&
			   (consent_clicked(auth_job, nendo.id("ImportContinue"), .Enabled) ||
				    (action == .Pressed && kb_focus == "ImportContinue" && visible)) {
				import_resume(auth_job, choice.command)
			} else if choice.retry && login_activated("ImportRetry", action) {
				import_resume(auth_job, .Retry)
			} else if action == .Pressed && kb_focus == "LoginCancel" {
				auth_cancel(ui)
			}
			return
		}
		if auth_job.reviewing && (clicked("LoginAllow") || rl.IsKeyPressed(.ENTER)) {auth_allow()}
		if clicked("LoginPairCopy") {copy_text(ui, ui.login_uri, tr("Pairing link copied"))}
		if clicked("LoginApproval") {nip46_auth_url(ui, auth_job.signer_state.auth_url)}
		return // a sign-in is in flight; the pane shows its progress
	}

	when LOGIN_SCAN_AVAILABLE {
		if ui.login_scan != nil {
			if clicked("LoginScanCancel") || rl.IsKeyPressed(.ESCAPE) || rl.IsKeyPressed(.ENTER) {
				login_scan_stop(ui)
			} else if login_scan_done(ui.login_scan) {
				login_scan_stop(ui, !login_scan_focus_lost(ui.login_scan, rl.IsWindowFocused()))
			}
			return
		}
		if ui.login_method == .Import {
			scan := consent_clicked(&ui.login_scan_consent, nendo.id("LoginScan"), .Enabled)
			action := control_keys([]string{"LoginInput", "LoginScan"})
			if action == .Moved {
				onboard_reveal_field("LoginCard", kb_focus)
				return
			}
			if mouse_pressed() {kb_focus = ""}
			if scan || (action == .Pressed && kb_focus == "LoginScan") {
				if rl.IsWindowFocused() && ui.login_scan_consent.consent_rect.height > 0 {
					ui.login_scan_consent = {}
					login_scan_start(ui)
				}
				return
			}
		}
	}

	if clicked("LoginBack") ||
	   (rl.IsKeyPressed(.ESCAPE) && (ui.add_account_open || ui.login_method != .Menu)) {
		login_back(ui)
		return
	}

	if ui.login_method == .Import && kb_focus == "LoginScan" {return}
	if ui.login_method in LOGIN_FIELD_METHODS {
		field_mouse(ui, &ui.login_input, "LoginInput", 16)
		before_len := len(ui.login_input)
		before_edit := ui.ed.last_edit_time
		before_undo, before_redo := len(ui.ed.undo), len(ui.ed.redo)
		edit_text(ui, &ui.login_input)
		if clicked("LoginPaste") {
			ed_begin(ui, &ui.login_input)
			ui.ed.selection = {0, len(ui.login_input)}
			edit.input_text(&ui.ed, strings.trim_space(string(rl.GetClipboardText())))
			ed_end(ui, &ui.login_input)
		}
		if len(ui.login_input) != before_len ||
		   ui.ed.last_edit_time != before_edit ||
		   len(ui.ed.undo) != before_undo ||
		   len(ui.ed.redo) != before_redo ||
		   clicked("LoginPaste") {
			ui.login_error = ""
			login_input_error = false
		}
		if clicked("LoginShow") {login_show = !login_show}
	}

	if ui.login_method == .Menu {
		if login_activated("LoginLocal", key) && local_signer_found {
			kb_focus = ""
			login_input_error = false
			start_auth(ui, client, "", .Local)
			return
		}
		if login_activated("LoginCreate", key) {
			kb_focus = ""
			login_input_error = false
			start_auth(ui, client, "", .Create)
			return
		}
		if clicked("LoginExisting") {
			ui.login_method = .Existing
			delete(ui.login_error)
			ui.login_error = ""
			return
		}
		if !first_menu {return}
	}
	if ui.login_method == .Existing {
		if account_signing_in() == nil {
			for account, i in ui.signed_out_accounts {
				if !clicked(fmt.tprintf("LoginResume%d", i)) {continue}
				ui.login_error = ""
				account_job_start(account_job_new(ui, client, .Sign_In, account.id_hex))
				return
			}
		}
	}
	if ui.login_method == .Existing || first_menu {
		if login_activated("LoginImportBtn", key) {
			ui.login_method = .Import
		} else if login_activated("LoginBunkerBtn", key) {
			ui.login_method = .Bunker
		} else if login_activated("LoginPairBtn", key) {
			ui.login_method = .Pair
			append(&ui.login_input, ..transmute([]u8)string(DEFAULT_RELAYS[0]))
		}
		if first_menu && ui.login_method != .Menu {
			delete(ui.login_error)
			ui.login_error = ""
			login_input_error = false
		}
		return
	}

	submitted := rl.IsKeyPressed(.ENTER) || clicked("LoginGo")
	if submitted {login_input_error = true}
	if submitted &&
	   ui.login_method == .Bunker &&
	   strings.trim_space(string(ui.login_input[:])) == "" {
		delete(ui.login_error)
		ui.login_error = strings.clone(tr("Enter your bunker link to continue."))
		return
	}
	if submitted &&
	   ui.login_method == .Bunker &&
	   !strings.has_prefix(strings.trim_space(string(ui.login_input[:])), "bunker://") {
		ui.login_error = strings.clone(
			tr("That isn't a bunker link. Double-check it and try again."),
		)
		return
	}
	if submitted &&
	   len(ui.login_input) > 0 &&
	   (ui.login_method == .Pair || ui.login_method == .Bunker) {
		input := string(ui.login_input[:])
		if warning := signer_relay_warning(client, ui.login_method, input); warning != "" {
			delete(ui.login_error)
			ui.login_error = strings.clone(warning)
			return
		}
	}

	// Reject anything but a well-formed nsec before the runtime sees it:
	// it reads other input as a public identity, and either way answers
	// with a raw parse error ("invalid Nostr public key", "invalid nsec
	// or secret key") that tells the user nothing about the fix.
	if submitted && ui.login_method == .Import {
		if len(ui.login_input) == 0 {
			delete(ui.login_error)
			ui.login_error = strings.clone(tr("Enter your nsec to continue."))
			return
		}
		hrp, key, ok := bech32_decode(string(ui.login_input[:]))
		if !ok || hrp != "nsec" || len(key) != 32 {
			ui.login_error = strings.clone(
				tr(
					ok && hrp == "ncryptsec" ? N_("That key is encrypted (ncryptsec), but this form accepts an nsec. Use the encrypted export with its password and a tool that supports NIP-49.") : N_("That key isn't an nsec. Double-check it and try again."),
				),
			)
			return
		}
	}

	if submitted && len(ui.login_input) > 0 {
		login_input_error = false
		if ui.login_method == .Import {
			start_auth(ui, client, string(ui.login_input[:]), .Import)
			if auth_job != nil {forget_import_input(ui)}
		} else {
			start_remote_auth(ui, client, ui.login_method, string(ui.login_input[:]))
		}
	}
}

// Chat selection clicks and the composer.
// ponytail: send_text blocks the UI thread; worker thread comes with
// the subscriptions phase.
// The input buffer that currently receives typed characters.
active_buf :: proc(ui: ^Ui_State) -> ^[dynamic]u8 {
	if ui.focus == .ContactNick {return &ui.contact_nick_input}
	if ui.focus == .ContactNote {return &ui.contact_edit.note}
	if ui.focus == .Device_Name {return &ui.devices.name}
	if ui.focus == .Device_Own_Name {return &ui.devices.own_name}
	if ui.folder_open {
		if ui.focus == .FolderDescription {return &ui.folder_description}
		if ui.focus == .FolderIncludeSearch {return &ui.folder_include_search}
		if ui.folder_mode != .Move && ui.focus == .FolderColor {return &ui.folder_color_input}
		if ui.folder_mode != .Move &&
		   ui.focus == .FolderRule &&
		   ui.folder_rule_focus < len(ui.folder_rules) {
			return &ui.folder_rules[ui.folder_rule_focus].input
		}
		return ui.folder_mode == .Move ? &ui.folder_search : &ui.folder_input
	}
	if ui.theme_edit && len(ui.theme_fields) > 0 {
		return &ui.theme_fields[clamp(ui.theme_edit_idx, 0, len(ui.theme_fields) - 1)]
	}
	if ui.new_chat_open {
		if ui.focus == .NC_Search {return &ui.nc_search}
		if ui.focus == .NC_Description {return &ui.nc_description}
		return ui.focus == .NC_Name ? &ui.nc_name : &ui.nc_member
	}
	if ui.page == .Profile {
		#partial switch ui.focus {
		case .Relay:
			return &ui.relay_input
		case .About:
			return &ui.about_input
		case .Nip05:
			return &ui.nip05_input
		case .Lud16:
			return &ui.lud16_input
		}
		return &ui.name_input
	}
	if ui.show_members {
		if ui.focus == .Nick {
			return &ui.nick_input
		}
		if ui.focus == .Desc {
			return &ui.desc_input
		}
		return ui.focus == .Rename ? &ui.rename_input : &ui.invite_input
	}
	if ui.search_open {
		return &ui.search_input
	}
	if ui.focus == .Filter {
		return &ui.sidebar_filter
	}
	if ui.focus == .SettingsSearch {
		return &ui.settings_search
	}
	if ui.focus == .Relay {
		return &ui.relay_input
	}
	if ui.focus == .Nick {
		return &ui.nick_input
	}
	if ui.focus == .KP {
		return &ui.kp_input
	}
	if ui.focus == .Inbox {
		return &ui.inbox_input
	}
	if ui.focus == .Fetch {
		return &ui.fetch_input
	}
	if ui.focus == .Client {
		return &ui.client_input
	}
	if ui.focus == .Socks5 {
		return &ui.socks5_input
	}
	if ui.focus == .Socks5User {return &ui.socks5_username}
	if ui.focus == .Socks5Password {return &ui.socks5_password}
	if ui.focus == .Gm {
		return &ui.gm_input
	}
	if ui.focus == .ExportPw {
		return export_buffer(ui)
	}
	if ui.focus == .BackupPw {
		return &ui.backup_pw
	}
	if ui.focus == .EmojiName {
		return &ui.emoji_name
	}
	if ui.focus == .EmojiSetsQuery {
		return &ui.emoji_sets_query
	}
	return &ui.compose
}

@(private)
retry_pending :: proc(ui: ^Ui_State, client: ^marmot.Client, p: ^Pending_Send) {
	if begin_pending_retry(ui, p, .Manual) {spawn_send(ui, client, p)}
}

handle_chat :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	overview_captured := false,
	enter_owner: Maybe(Composer_Enter_Owner) = nil,
) {
	if owner, captured := enter_owner.?; captured && owner != composer_enter_owner(ui) {
		rl.DiscardComposerEnter()
	}
	if slash_open(ui) &&
	   mouse_pressed() &&
	   !nendo.pointer_over(nendo.id("SlashMenu")) &&
	   !nendo.pointer_over(nendo.id("ComposeClip")) {
		ui.slash.dismissed = true
	}
	if clicked("ChatBack") {
		phone_back_action(ui)
		return
	}
	if ui.location_open {
		handle_geo_picker(ui, client)
		return
	}
	if ui.sticker_open || ui.picker_open {return}
	if preview_shown {return}
	// A shared theme is taken only on the tap: adopt_theme writes it
	// under the data dir and returns its slot, which then applies.
	for msg, i in ui.messages {
		if ui.selected < 0 ||
		   len(msg.theme_name) == 0 ||
		   !clicked(fmt.tprintf("ThemeApply%d", u32(i))) {
			continue
		}
		slot := adopt_theme(msg.theme_toml)
		if slot < 0 {
			set_status(
				ui,
				strings.clone(tr("Couldn't use that theme. It isn't a theme this version reads.")),
				.Error,
			)
			return
		}
		ui.theme = slot
		apply_theme(ui.theme, ui.accent)
		save_settings(ui)
		toast(ui, tr("Theme applied"))
		return
	}

	if client == nil || ui.account_ref == "" {
		return
	}

	// The peer popup owns input while open (handle_pages runs it).
	if ui.peer_open {
		return
	}

	// The get-started checklist stands in for the timeline until the
	// account has a chat.
	if ui.page == .Chats && ui.selected < 0 && onboard_pending(ui) && handle_onboard(ui, client) {
		return
	}

	// New chat flow captures everything while open.
	if clicked("RailNotes") {open_notes(ui, client); return}
	if clicked("NewChatBtn") {
		open_new_chat(ui, client)
		return
	}
	if ui.new_chat_open {
		handle_new_chat(ui, client)
		return
	}
	// Forward picker captures everything while open (before the rail
	// row clicks, so a pick can't also select the chat under it).
	if ui.selected >= 0 && ui.fwd_open {
		handle_forward(ui, client)
		return
	}
	// Openverse image-search modal, same early capture.
	if ui.selected >= 0 && ui.ov_open {
		handle_openverse(ui, client)
		return
	}
	if ui.selected >= 0 &&
	   thread_can_send(ui) &&
	   (ui.stt.file == nil || ui.stt.message != "") &&
	   nendo.element(nendo.id("ComposeBox")).found {
		if handle_effects(ui) || handle_composer_menu(ui, client) {return}
	}

	// The rail row menu and its folder modal capture everything while
	// open (before the row clicks, so a menu click can't also select
	// the chat under it).
	if ui.row_menu >= 0 {
		handle_row_menu(ui, client)
		return
	}
	if handle_folder_navigation(ui) {
		return
	}
	if ui.page == .Chats && (rl.IsMouseButtonPressed(.RIGHT) || long_pressed) {
		for _, i in ui.chats {
			if nendo.pointer_over(nendo.id("ChatRow", u32(i))) {
				open_row_menu(ui, i)
				return
			}
		}
	}

	if mouse_released() {
		for msg, i in ui.messages {
			if ui.selected >= 0 &&
			   msg.sticker.sha != "" &&
			   clicked_indexed("MessageSticker", u32(i)) {sticker_show(ui, msg.sticker); return}
		}
		for _, i in ui.chats {
			if nendo.pointer_over(nendo.id("ChatMenu", u32(i))) {
				open_row_menu(ui, i)
				return
			}
			if nendo.pointer_over(nendo.id("ChatRow", u32(i))) {
				select_chat(ui, client, i)
				break
			}
		}
		for &p, i in ui.pending {
			if ui.selected < 0 || ui.selected >= len(ui.chats) {break}
			if !pending_in_timeline(ui, p) || !thread_contains(ui, p.thread, p.group_id) {continue}
			if nendo.pointer_over(nendo.id("MessageMore", 0xF00000 + u32(i) * 8)) {
				excerpt_toggle(&p.excerpt, 0xF00000 + u32(i) * 8)
				return
			}
			if !pending_can_delete(p, time.tick_now()) {
				continue
			}
			if nendo.pointer_over(nendo.id("PendingDelete", u32(i))) ||
			   nendo.pointer_over(nendo.id("PendingDeleteEnd", u32(i))) {
				delete_pending(ui, i)
				return
			}
		}
	}

	// Open edit-history modal captures everything while open.
	if ui.selected >= 0 && ui.hist_open {
		if rl.IsKeyPressed(.ESCAPE) ||
		   (mouse_released() &&
				   (clicked("HistClose") || !nendo.pointer_over(nendo.id("HistModal")))) {
			ui.hist_open = false
		}
		return
	}
	// Open raw-event modal captures everything while open.
	if ui.selected >= 0 && ui.raw_open {
		if rl.IsKeyPressed(.ESCAPE) ||
		   (mouse_released() &&
				   (clicked("RawClose") || !nendo.pointer_over(nendo.id("RawModal")))) {
			ui.raw_open = false
			return
		}
		if clicked("RawCopy") {
			copy_text(ui, ui.raw_json, tr("Copied"))
		}
		return
	}
	// Open encryption-info modal captures everything while open.
	if ui.selected >= 0 && ui.enc_open {
		if rl.IsKeyPressed(.ESCAPE) ||
		   (mouse_released() &&
				   (clicked("EncClose") || !nendo.pointer_over(nendo.id("EncModal")))) {
			ui.enc_open = false
			return
		}
		if clicked("EncCopyId") && ui.selected >= 0 {
			copy_text(ui, ui.chats[ui.selected].group_id, tr("Group id copied"))
		}
		return
	}
	// Open mentions inbox captures everything while open.
	if ui.selected >= 0 && ui.mi_open && !clicked("ChatHeadMore") {
		handle_mi(ui, client)
		return
	}
	// Open message context menu captures everything while open.
	if ui.selected >= 0 && ui.ctx_open {
		handle_ctx_menu(ui, client)
		return
	}
	if (rl.IsMouseButtonPressed(.RIGHT) || long_pressed) && ui.selected >= 0 {
		for msg, i in ui.messages {
			if !message_menu_allowed(ui, msg) {continue}
			if nendo.pointer_over(nendo.id("MsgRow", u32(i))) {
				open_msg_menu(ui, msg.id, .Pointer, msg.group)
				return
			}
		}
	}
	// The phone header's overflow menu holds the actions that do not fit
	// beside the title. Its rows reuse the header chips' ids, so the
	// handlers below run them unchanged; any other release closes it.
	if clicked("ChatHeadMore") {
		ui.mi_open = false
		ui.chat_head_menu = !ui.chat_head_menu
		return
	}
	if ui.chat_head_menu {
		if rl.IsKeyPressed(.ESCAPE) {
			ui.chat_head_menu = false
			return
		}
		if mouse_released() {
			ui.chat_head_menu = false
			if !nendo.pointer_over(nendo.id("ChatHeadMenu")) {return}
		}
	}

	if clicked("ChatListClearSearch") || clicked("FilterClear") {
		clear(&ui.sidebar_filter)
		refresh_filter_hits(client, ui)
		ui.focus = .Filter
		return
	}
	if field_mouse(ui, &ui.sidebar_filter, "FilterBox") {
		ui.focus = .Filter
		return
	}
	if ui.focus == .Filter {
		before := strings.clone(string(ui.sidebar_filter[:]), context.temp_allocator)
		edit_text(ui, &ui.sidebar_filter)
		if rl.IsKeyPressed(.ESCAPE) {
			clear(&ui.sidebar_filter)
			ui.focus = .Compose
		}
		// Body hits are cached, not scanned per frame; recompute only on
		// an actual text change.
		if string(ui.sidebar_filter[:]) != before {
			refresh_filter_hits(client, ui)
		}
		// Escape closed the filter; it must not reach the composer below.
		if rl.IsKeyPressed(.ESCAPE) {
			return
		}
	}

	if !overview_captured && inbox_overview_keys(ui, client) {return}

	if ui.selected < 0 {
		return
	}

	if clicked("ThreadPlacementRetry") && thread_placement_state(ui) == .Error {
		if !thread_check_placement(ui) && client != nil {
			timeline_start(client, ui, string(ui.search_input[:]))
		}
		return
	}

	hold_media := chat_holds_media(ui.chats[ui.selected])
	if !hold_media && clicked("FilesBtn") {
		ui.group_files_open = !ui.group_files_open
		ui.show_members = false
		ui.group_files_type, ui.group_files_sender, ui.group_files_menu = .All, "", .None
		if ui.search_open {
			ui.search_open = false
			clear(&ui.search_input)
			load_timeline(client, ui)
		}
		ui.focus = .Compose
		return
	}
	if !ui.show_members && handle_message_pin(ui, client) {return}
	if clicked("JumpLatest") {
		ui.gs_jump_pending = false
		ui.reading_pending = {}
		ui.scroll_settle = 0
		jump_clear(ui)
		scroll_residual = {}
		if ui.tl_has_after {
			timeline_start(client, ui, "")
		}
		ui.scroll_pending = true
		return
	}
	// Infinite scroll: nearing the top of loaded history pulls in the
	// next page. The pagination anchor re-pins the viewport on the old
	// topmost row, so the trigger doesn't re-fire until the user scrolls
	// up through the new page (short content refills until it overflows).
	// A pending jump or bottom snap means the offset isn't settled yet.
	if ui.tl_has_more &&
	   !ui.search_open &&
	   len(ui.jump_id) == 0 &&
	   !ui.scroll_pending &&
	   len(thread_cur(ui)) == 0 {
		if data := nendo.scroll(nendo.id("Timeline"));
		   data.found && data.position.y > -TL_FETCH_MARGIN {
			timeline_paginate(ui, .Older)
		}
	}
	if ui.tl_has_after && !ui.search_open && len(ui.jump_id) == 0 && !ui.scroll_pending {
		if data := nendo.scroll(nendo.id("Timeline"));
		   data.found &&
		   data.content.height + data.position.y - data.viewport.height < TL_FETCH_MARGIN {
			timeline_paginate(ui, .Newer)
		}
	}

	// The Settings chip toggles group settings; the header's avatar and
	// title only open it.
	settings_shown := ui.show_members && ui.info_tab == .Settings
	if clicked("GroupSettingsBtn") && settings_shown {
		close_group_info(ui)
		return
	}
	if (clicked("GroupSettingsBtn") || clicked("ChatHeadInfo")) && !settings_shown {
		open_group_info(ui, client, .Settings)
		return
	}
	if ui.group_files_open && !clicked("MembersBtn") && !clicked("SearchBtn") {
		handle_group_files(ui)
		return
	}
	if timeline_keys(ui, client) {return}
	// A DM with someone you blocked has no composer to type into.
	blocked_dm := blocked_peer(ui)
	read_only := ui.chats[ui.selected].archived || hold_media
	compose_read_only := read_only || composer_reinitialized(ui)
	info_blocks_text :=
		ui.show_members &&
		(selected_chat_is_dm(ui) ||
				ui.focus == .Compose ||
				((ui.focus == .Invite || ui.focus == .Rename) &&
						!self_is_admin(ui, require_current = true)))
	typed_len := -1
	if ui.focus != .Filter &&
	   ui.focus != .Timestamp &&
	   (!compose_read_only || ui.focus == .Search || ui.show_members) &&
	   !info_blocks_text &&
	   (ui.stt.file == nil || ui.stt.message != "") &&
	   blocked_dm == "" {
		buf := active_buf(ui)
		if buf != &ui.compose || (!ui.poll_open && !ui.timestamp.open) {
			n := edit_text(ui, buf, buf == &ui.compose || buf == &ui.desc_input)
			if buf == &ui.compose {typed_len = n}
		}
	}
	if len(ui.thread_stack) > 0 && clicked("ThreadBack") {
		thread_back(ui)
		return
	}
	if !ui.poll_open && !ui.timestamp.open {compose_mouse(ui)}
	if ui.search_open &&
	   !clicked("SearchClear") &&
	   field_mouse(ui, &ui.search_input, "SearchBox") {
		ui.focus = .Search
		return
	}

	if ui.stt.file != nil && ui.stt.message == "" {
		if rl.IsKeyPressed(.ESCAPE) {
			stt_stop(ui)
		} else if rl.IsKeyPressed(.ENTER) {
			stt_finish(ui)
		}
		return
	}
	// Voice recording swallows the composer keys while active.
	if voice_active() {
		enter := !rl.HasTouch() && rl.IsKeyPressed(.ENTER)
		if clicked("VoiceCancel") || rl.IsKeyPressed(.ESCAPE) {
			voice_cancel()
		} else if clicked("VoiceSend") {
			voice_send(ui, client)
		} else if clicked("VoiceStop") || (enter && !voice.review) {
			voice_finish()
		} else if clicked("VoicePlay") || enter {
			voice_toggle_playback()
		}
		return
	}
	if !ui.poll_open &&
	   !compose_read_only &&
	   blocked_dm == "" &&
	   nendo.element(nendo.id("ComposeClip")).found &&
	   handle_slash_menu(ui, typed_len) {return}
	if !compose_read_only && blocked_dm == "" && handle_composer_action(ui) {return}
	for _, i in ui.staged {
		if mouse_released() && nendo.pointer_over(nendo.id("StagedX", u32(i))) {
			remove_staged(ui, i)
			return
		}
	}
	if clicked("MlsBadge") {
		delete(ui.enc_epoch)
		ui.enc_epoch = ""
		if ui.selected >= 0 {
			st: ^marmot.Group_Mls_State_Head
			account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
			group := strings.clone_to_cstring(
				ui.chats[ui.selected].group_id,
				context.temp_allocator,
			)
			if marmot.group_mls_state(client, account, group, &st) == .OK {
				ui.enc_epoch = fmt.aprintf("%d", st.epoch)
				marmot.app_group_mls_state_free(st)
			}
		}
		ui.enc_open = true
		return
	}
	if clicked("BellBtn") {
		mi_refresh(ui, client)
		ui.mi_open = true
		// Opening counts as seeing them; the badge clears. Cards keep
		// the unread accent from this refresh.
		for hit in ui.mi_hits {
			mi_mark_read(ui, hit.msg_id)
		}
		save_settings(ui)
		return
	}
	if !selected_chat_is_dm(ui) && clicked("MembersBtn") {
		if ui.show_members && ui.info_tab == .Members {
			close_group_info(ui)
			return
		}
		open_group_info(ui, client, .Members)
		return
	}
	if clicked("SearchBtn") {
		timestamp_picker_close(ui)
		ui.group_files_open = false
		// From members or settings, Search returns to the conversation
		// with the search open rather than toggling a hidden bar.
		if ui.show_members {
			close_group_info(ui)
			ui.search_open = true
		} else {
			ui.search_open = !ui.search_open
		}
		ui.focus = ui.search_open ? .Search : .Compose
		if !ui.search_open {
			clear(&ui.search_input)
			load_timeline(client, ui)
		}
		return
	}

	// Pending-invite banner.
	if ui.chats[ui.selected].pending {
		if clicked("InviteAccept") {
			account_job_start(account_job_new(ui, client, .Accept))
			return
		}
		if clicked("InviteDecline") {
			confirm_ask(ui, .Decline_Invite, "", ui.chats[ui.selected].title)
			return
		}
	} else if action := recovery_input(ui, client); action != .Read {
		recovery_start(&ui.recovery, action)
	}

	if ui.show_members {
		handle_members(ui, client)
		return
	}

	if blocked_dm != "" && clicked("BlockedUnblock") {
		unblock_account(ui, blocked_dm)
		return
	}

	if mouse_released() {
		for msg, i in ui.messages {
			if translation_action(ui, msg, u32(i)) {return}
			for slot, attachment in msg.attachments {
				if slot.kind != .Audio {continue}
				if translation_action(
					ui,
					msg,
					msg_slot_id(u32(i), attachment),
					.Transcript,
					attachment,
				) {return}
			}
		}
	}

	if ui.search_open {
		if clicked("SearchClear") || clicked("TimelineClearSearch") {
			ed_set(ui, &ui.search_input, "")
			touch_field = {}
			ui.focus = .Search
			load_timeline(client, ui)
			return
		}
		if strings.trim_space(string(ui.search_input[:])) == "" &&
		   timeline_job != nil &&
		   timeline_job.search != "" {
			load_timeline(client, ui)
		} else if rl.IsKeyPressed(.ENTER) {
			load_timeline(client, ui, string(ui.search_input[:]))
		}
		if rl.IsKeyPressed(.ESCAPE) {
			ui.search_open = false
			ui.focus = .Compose
			clear(&ui.search_input)
			load_timeline(client, ui)
		}
		return
	}

	if hold_media {return}
	if ui.poll_open &&
	   !compose_read_only &&
	   blocked_dm == "" &&
	   nendo.element(nendo.id("PollFields")).found &&
	   handle_poll(ui, client) {return}
	if ui.timestamp.open &&
	   nendo.element(nendo.id("TimestampFields")).found &&
	   handle_timestamp_picker(ui) {return}

	// Per-message row actions.
	if mouse_released() {
		for msg, i in ui.messages {
			if msg.unsupported && nendo.pointer_over(nendo.id("EventDataButton", u32(i))) {
				event_data_open(
					&ui.event_data,
					.Timeline,
					msg.id,
					msg.event_summary.title,
					msg.sender,
					msg.at_full,
					msg.group,
				)
				return
			}
			if nendo.pointer_over(nendo.id("BlockedToggle", u32(i))) {
				key := message_scope_key(msg.group, msg.id)
				if ui.blocked_open[key] {
					owned, _ := delete_key(&ui.blocked_open, key)
					delete(owned)
				} else {
					ui.blocked_open[strings.clone(key)] = true
				}
				return
			}
			for &secret, j in msg.secrets {
				if !msg.deleted &&
				   nendo.pointer_over(nendo.id("MsgReveal", u32(i) * 4096 + u32(j))) {
					secret.open = !secret.open
					ui.messages[i].row_measure = {}
					return
				}
				if !secret.open {break}
			}
			if nendo.pointer_over(nendo.id("MessageMore", u32(i) * 4096)) {
				excerpt_toggle(&ui.messages[i].excerpt, u32(i) * 4096)
				ui.messages[i].row_measure = {}
				return
			}
			if len(msg.id) == 0 {
				continue
			}
			// The face and sender name share one profile action, including you.
			if nendo.pointer_over(nendo.id("MsgAvatar", u32(i))) ||
			   nendo.pointer_over(nendo.id("MsgSender", u32(i))) {
				open_peer(ui, client, msg.sender_id, msg.sender, msg.pic_url)
				return
			}
			if msg.edited && nendo.pointer_over(nendo.id("MsgEdited", u32(i))) {
				ui.hist_open = true
				for v in ui.hist_versions {delete(v.at); delete(v.text); blocks_free(v.blocks)}
				clear(&ui.hist_versions)
				ui.hist_original = false
				ui.hist_ticket = spawn_op(
					ui,
					client,
					.History,
					msg.id,
					"",
					source_group = msg.group,
				)
				return
			}
			// Wave button on a member_added row: greet the new member
			// with a wave emoji plus the composer's mention format.
			msg_read_only := read_only || message_group_reinitialized(ui, msg.group)
			if !compose_read_only &&
			   len(msg.sys_added_hex) > 0 &&
			   nendo.pointer_over(nendo.id("SysWave", u32(i))) {
				if npub := hex_npub(msg.sys_added_hex); len(npub) > 0 && !thread_send_paused(ui) {
					queue_send(ui, client, fmt.tprintf("👋 @%s", npub))
				}
				return
			}
			if !msg_read_only && nendo.pointer_over(nendo.id("MsgReply", u32(i))) {
				start_reply(ui, msg)
				return
			}
			if !msg_read_only &&
			   message_can_edit(msg) &&
			   nendo.pointer_over(nendo.id("MsgEdit", u32(i))) {
				start_edit(ui, msg)
				return
			}
			if !msg_read_only && msg.mine && nendo.pointer_over(nendo.id("MsgDel", u32(i))) {
				confirm_ask(ui, .Delete_All, msg.id, msg_preview(msg), source_group = msg.group)
				return
			}
			if !msg_read_only && len(msg.reactions) > 0 {
				seed := message_seed(msg.id, msg.group)
				for chip in msg.reactions {
					if nendo.pointer_over(reaction_chip_id(seed, chip.emoji)) {
						message_op(
							ui,
							client,
							chip.mine ? .Unreact : .React,
							msg.id,
							chip.emoji,
							msg.group,
						)
						return
					}
				}
			}
			for _, j in msg.poll_opts {
				if !msg_read_only &&
				   nendo.pointer_over(nendo.id("PollOptRow", u32(i) * 64 + u32(j))) {
					poll_vote(ui, client, &ui.messages[i], j)
					return
				}
			}
			if nendo.pointer_over(nendo.id("MsgThread", u32(i))) ||
			   nendo.pointer_over(nendo.id("MsgThreadChip", u32(i))) {
				thread_push(ui, msg.id, msg.group)
				return
			}
		}
		if clicked("ReplyCancel") {
			clear_reply(ui)
			quick_react_new_route(ui)
			return
		}
		if clicked("EditCancel") {
			cancel_edit(ui)
			return
		}
	}

	if compose_read_only {
		test_send_now = false
		if rl.IsKeyPressed(.ESCAPE) {clear_reply(ui)}
		return
	}
	if ui.poll_open || ui.timestamp.open {return}

	// The @-mention and :shortcode: popovers consume Escape/Enter/arrows
	// while open.
	if handle_mention(ui, client) {
		return
	}
	if handle_shortcode(ui) {
		return
	}

	// Escape in the composer steps out of an edit or a reply. It never
	// clears the draft: that would throw away typed text with no way back.
	if ui.focus == .Compose && rl.IsKeyPressed(.ESCAPE) {
		if len(ui.editing) > 0 {
			cancel_edit(ui)
		}
		if ui.replying != "" {quick_react_new_route(ui)}
		clear_reply(ui)
	}

	// Up in an empty composer edits your latest message in this view.
	if ui.focus == .Compose &&
	   blocked_dm == "" &&
	   len(ui.compose) == 0 &&
	   len(ui.editing) == 0 &&
	   rl.IsKeyPressed(.UP) {
		#reverse for msg in ui.messages {
			if thread_contains(ui, msg.thread_of, msg.group) &&
			   message_can_edit(msg) &&
			   !message_group_reinitialized(ui, msg.group) {
				start_edit(ui, msg)
				return
			}
		}
	}

	submit_key := false
	if ui.focus == .Compose && !read_only && blocked_dm == "" {
		plain := rl.IsEnterPressed()
		newline := ui.prefs.enter_inserts_newline || rl.HasTouch()
		submit_key =
			ui.prefs.enter_inserts_newline ? rl.IsEnterPressed(.Shortcut) : plain && !newline
		if rl.IsEnterPressed(.Shift) || (plain && newline) {
			ed_begin(ui, &ui.compose)
			emoticon_swap(&ui.ed)
			edit.input_text(&ui.ed, "\n")
			ed_end(ui, &ui.compose)
		}
	}

	send := blocked_dm == "" && (submit_key || composer_clicked("SendBtn") || test_send_now)
	test_send_now = false
	if send {send_composer(ui, client)}
}

@(private)
send_composer :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if composer_reinitialized(ui) || new_send_paused(ui) {return}
	if message_overage(string(ui.compose[:])) > 0 {return}
	// Staged attachments send on their own only outside an edit (an
	// edit needs text and never sends them). A composer of only
	// whitespace counts as empty: it stays put rather than sending a
	// blank row.
	body := strings.trim_space(string(ui.compose[:]))
	has_text := body != ""
	if !has_text && len(ui.editing) > 0 {
		// An empty edit cancels like Escape, without sending the restored
		// draft or any staged attachments in this same frame.
		cancel_edit(ui)
		return
	}
	if stage_files_ready(ui) && (has_text || (len(ui.staged) > 0 && len(ui.editing) == 0)) {
		if ui.editing == "" && thread_send_paused(ui) {return}
		if ui.editing == "" && len(ui.staged) == 0 {
			if emoji := reaction_emoji(body); emoji != "" {
				if target := quick_react_message(ui); target != nil {
					message_op(ui, client, .React, target.id, emoji, target.group)
					ed_set(ui, &ui.compose, "")
					drop_draft(ui)
					clear_reply(ui)
				} else {
					set_status(
						ui,
						strings.clone(
							tr("Couldn't add a reaction. Choose a message and try again."),
						),
						.Error,
					)
				}
				return
			}
		}

		// Sending finishes a trailing emoticon: "ok :D" goes out as "ok 😃".
		ed_begin(ui, &ui.compose)
		ui.ed.selection = {len(ui.compose), len(ui.compose)}
		emoticon_swap(&ui.ed)
		ed_end(ui, &ui.compose)

		// The message leaves the composer rather than appearing above it.
		if len(ui.editing) == 0 && has_text {
			send_arc(ui, string(ui.compose[:]))
		}
		if has_text {
			if len(ui.editing) > 0 {
				queue_edit(ui, client)
				return
			} else {
				// Optimistic path: grayed row now, worker sends,
				// drain_sends settles it.
				queue_send(ui, client, string(ui.compose[:]))
			}
		}
		if len(ui.editing) == 0 {
			queue_staged(ui, client)
			ed_set(ui, &ui.compose, "")
			drop_draft(ui)
			fx_send_armed(ui)
			play_sound(.Send)
		}
		clear_reply(ui)
	}
}

// Staged attachments now go out through queue_staged (optimistic
// pending rows + upload worker); see the optimistic-send plumbing.

// Extension → MIME. Values are literals; Staged_File never frees them.
media_type_for :: proc(name: string) -> string {
	dot := strings.last_index_byte(name, '.')
	if dot < 0 {
		return "application/octet-stream"
	}
	switch strings.to_lower(name[dot:], context.temp_allocator) {
	case ".png":
		return "image/png"
	case ".jpg", ".jpeg":
		return "image/jpeg"
	case ".gif":
		return "image/gif"
	case ".webp":
		return "image/webp"
	case ".mp4":
		return "video/mp4"
	case ".webm":
		return "video/webm"
	case ".mp3":
		return "audio/mpeg"
	case ".m4a":
		return "audio/mp4"
	case ".ogg":
		return "audio/ogg"
	case ".wav":
		return "audio/wav"
	case ".stl":
		return "model/stl"
	case ".obj":
		return "model/obj"
	case ".fbx":
		return "model/fbx"
	case ".glb":
		return "model/gltf-binary"
	case ".gcode", ".gco":
		return "text/x-gcode"
	case ".pdf":
		return "application/pdf"
	case ".torrent":
		return "application/x-bittorrent"
	case ".txt":
		return "text/plain"
	}
	return "application/octet-stream"
}

// Keep the placeholder in its draft while the worker reads and decodes.
stage_file :: proc(ui: ^Ui_State, path: string) {
	base := path
	if slash := strings.last_index_byte(path, '/'); slash >= 0 {
		base = path[slash + 1:]
	}
	when ODIN_OS == .Windows {
		if slash := strings.last_index_byte(base, '\\'); slash >= 0 {base = base[slash + 1:]}
	}
	job := new(Stage_Load)
	job.path = strings.clone(path)
	job.media_type = media_type_for(base)
	job.index = len(stage_loads)
	append(&stage_loads, job)
	append(
		&ui.staged,
		Staged_File{name = strings.clone(base), media_type = job.media_type, load = job},
	)
	job.worker = thread.create(stage_file_worker)
	job.worker.data = job
	thread.start(job.worker)
}

// Stage bytes already in memory (a pasted picture's). Takes ownership
// of data; images also decode a thumbnail
// texture, reused as the send's dim.
stage_bytes :: proc(ui: ^Ui_State, base: string, data: []u8) {
	media_type := media_type_for(base)
	tex: ^rl.Texture2D
	if strings.has_prefix(media_type, "image/") {
		ext := strings.clone_to_cstring(
			fmt.tprintf(".%s", strings.trim_prefix(media_type, "image/")),
			context.temp_allocator,
		)
		image := rl.LoadImageFromMemory(ext, raw_data(data), i32(len(data)))
		if image.data != nil {
			tex = new(rl.Texture2D)
			tex^ = rl.LoadTextureFromImage(image)
			rl.UnloadImage(image)
		} else if !webp_animated(data) {
			// The clipboard can hand over a cut-off picture (a compositor
			// that stops writing at a full pipe gives exactly 64 KiB).
			// Sent as is, it lands as a tile no one can open.
			delete(data)
			set_status(
				ui,
				strings.clone(tr("Couldn't read the copied image. Copy it again and try again.")),
				.Error,
			)
			return
		}
	}
	append(
		&ui.staged,
		Staged_File{name = strings.clone(base), media_type = media_type, data = data, tex = tex},
	)
}

remove_staged :: proc(ui: ^Ui_State, index: int) {
	staged_file_free(&ui.staged[index])
	ordered_remove(&ui.staged, index)
}

// Ctrl+V in the composer: a picture or files copied elsewhere stage as
// attachments instead of pasting bytes as text. False when the
// clipboard holds neither, so the caller pastes text as usual.
PASTE_IMAGES := [?]struct {
	mime: cstring,
	name: string,
} {
	{"image/png", "pasted.png"},
	{"image/jpeg", "pasted.jpg"},
	{"image/gif", "pasted.gif"},
	{"image/webp", "pasted.webp"},
}

paste_clipboard_files :: proc(ui: ^Ui_State) -> bool {
	if !thread_can_send(ui) {return false}
	for m in PASTE_IMAGES {
		data := rl.GetClipboardBytes(m.mime)
		if len(data) == 0 {
			delete(data)
			continue
		}
		stage_bytes(ui, m.name, data)
		return true
	}

	// A file-manager copy offers paths instead: one percent-encoded
	// "file:///home/me/a%20b.png" URI per line.
	uris := rl.GetClipboardBytes("text/uri-list", context.temp_allocator)
	staged := false
	for line in strings.split_lines(string(uris), context.temp_allocator) {
		uri := strings.trim_space(line)
		if !strings.has_prefix(uri, "file://") {
			continue
		}
		path := uri_unescape(uri[len("file://"):])
		when ODIN_OS == .Windows {
			// file:///C:/... names a drive; file://server/share/... is UNC.
			if len(path) >= 3 && path[0] == '/' && path[2] == ':' {
				path = path[1:]
			} else if !strings.has_prefix(path, "/") {
				path = fmt.tprintf("//%s", path)
			}
		}
		stage_file(ui, path)
		staged = true
	}
	return staged
}

// %XX → byte, for the file:// URIs on the clipboard.
uri_unescape :: proc(uri: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for i := 0; i < len(uri); i += 1 {
		if uri[i] == '%' && i + 2 < len(uri) {
			if v, ok := strconv.parse_uint(uri[i + 1:i + 3], 16); ok {
				strings.write_byte(&b, u8(v))
				i += 2
				continue
			}
		}
		strings.write_byte(&b, uri[i])
	}
	return strings.to_string(b)
}

// Open the picker anchored near the pointer, clamped on-window.
open_picker :: proc(ui: ^Ui_State, target: string, group := "") {
	picker_commit_recents(ui)
	if target != "" || ui.picker_mode != .Message {ui.sticker_tab = false; ui.gif_tab = false}
	if ui.sticker_tab {sticker_library_open(ui)}
	m := rl.GetMousePosition()
	ui.picker_open = true
	ui.picker_target = target
	ui.picker_target_group = group
	// Typing in the picker filter steals the shared edit state, so
	// remember where in the composer the pick should land.
	_, _, head := field_sel(ui, &ui.compose)
	ui.picker_return = head
	ui.focus = tap_size() ? .Compose : .Picker
	if tap_size() {touch_field = {}; compose_keyboard = false}
	clear(&ui.picker_filter)
	ui.picker_group = .Custom
	ui.picker_pack, ui.picker_pack_revision = 0, 0
	ui.picker_selection = {}
	ui.picker_pressed_category = {}
	ui.picker_reveal = false
	ui.picker_query_id = nendo.id("").id
	ui.picker_browse_scroll = {}
	for name in ([4]string{"PickerGrid", "PickerCategories", "PkCustomRow", "PkRecentRow"}) {
		if scroll := nendo.scroll(nendo.id(name)); scroll.found {scroll.position^ = {}}
	}
	h: f32 = ui.picker_mode == .Group_Image ? 568 : 448 // emoji_picker's panel height + 8
	ui.picker_x, ui.picker_y = panel_pos(m.x / UI_ZOOM - 200, m.y / UI_ZOOM - h - 4, 408, h)
	if ui.gif_tab {gif_open(ui)}
}

// Insert into the composer, or close after a reaction or settings pick.
pick_emoji :: proc(ui: ^Ui_State, client: ^marmot.Client, emoji: string) {
	// A group image takes at most two; a rejected pick is not a use.
	if ui.picker_mode == .Group_Image && len(ui.gemoji) >= EMOJI_MIX_MAX {
		set_status(ui, strings.clone(tr("Choose at most two emoji.")), .Error)
		return
	}
	// Defer reordering until dismissal so a second tap lands on the same cell.
	for used, i in ui.picker_used {
		if used == emoji {delete(used); ordered_remove(&ui.picker_used, i); break}
	}
	append(&ui.picker_used, strings.clone(emoji))
	if len(ui.picker_used) > 8 {delete(ui.picker_used[0]); ordered_remove(&ui.picker_used, 0)}

	if ui.picker_mode == .Group_Image {
		gemoji_add(ui, emoji)
		return
	}
	mode := ui.picker_mode
	// Settings "one-tap reactions" add: the pick lands in prefs, not
	// the composer.
	if mode == .Quick_Reaction {
		if len(ui.prefs.quick_reactions) < QUICK_MAX {
			append(&ui.prefs.quick_reactions, strings.clone(emoji))
		}
		close_picker(ui)
		save_settings(ui)
		return
	}
	if len(ui.picker_target) > 0 {
		message_op(ui, client, .React, ui.picker_target, emoji, ui.picker_target_group)
		close_picker(ui)
		return
	}
	// Insert at the composer caret saved when the picker opened.
	ed_begin(ui, &ui.compose)
	at := rune_snap(string(ui.compose[:]), ui.picker_return)
	ui.ed.selection = {at, at}
	edit.input_text(&ui.ed, emoji)
	ed_end(ui, &ui.compose)
	ui.picker_return = at + len(emoji)
	if !tap_size() {close_picker(ui)}
}

@(private)
picker_commit_recents :: proc(ui: ^Ui_State) {
	for used in ui.picker_used {
		for recent, i in ui.prefs.recent_emoji {
			if recent == used {delete(recent); ordered_remove(&ui.prefs.recent_emoji, i); break}
		}
		inject_at(&ui.prefs.recent_emoji, 0, used)
		if len(ui.prefs.recent_emoji) > 8 {delete(pop(&ui.prefs.recent_emoji))}
		ui.settings_dirty = true
	}
	clear(&ui.picker_used)
}

// Close the picker and return focus to where the picks were going.
close_picker :: proc(ui: ^Ui_State) {
	picker_commit_recents(ui)
	ui.picker_open = false
	ui.picker_target, ui.picker_target_group = "", ""
	ui.gif_reveal = false
	ui.sticker_reveal = false
	if ui.focus == .Picker {touch_field = {}}
	ui.focus = .Compose
	if ui.picker_mode == .Group_Image {
		ui.focus = ui.gemoji_dest == .New_Chat ? .NC_Name : .Invite
		gemoji_clear(ui)
	}
	ui.picker_mode = .Message
}

// Both edges can arrive in one poll. Use the painted rail, before it scrolls.
@(private)
picker_sample_click :: proc(ui: ^Ui_State) {
	ui.picker_batched_category = {}
	if !ui.picker_open ||
	   !rl.IsMouseButtonPressed(.LEFT) ||
	   !rl.IsMouseButtonReleased(.LEFT) {return}
	press, release := rl.GetLeftClickPoints()
	press = {press.x / UI_ZOOM, press.y / UI_ZOOM}
	release = {release.x / UI_ZOOM, release.y / UI_ZOOM}
	rail := nendo.element(nendo.id("PickerCategories"))
	if !rail.found ||
	   !pointer_in_bounds(rail.rect, press) ||
	   !pointer_in_bounds(rail.rect, release) {return}
	for index in 0 ..< len(PICKER_CATEGORIES) + len(picker_emoji_packs) {
		id := nendo.id("PickerCategory", u32(index))
		if !nendo.pointer_over(id) {continue}
		chip := nendo.element(id).rect
		if pointer_in_bounds(chip, press) &&
		   pointer_in_bounds(chip, release) {ui.picker_batched_category = id}
		return
	}
}

handle_picker :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if clicked("PickerClose") || rl.IsKeyPressed(.ESCAPE) {
		close_picker(ui)
		return
	}
	if picker_composer(ui) {
		if clicked_indexed(
			"PickerStickers",
			0,
		) {ui.gif_tab = false; ui.sticker_tab = true; ui.sticker_focus = 0; clear(&ui.picker_filter); sticker_library_open(ui); return}
		if clicked_indexed("PickerEmoji", 0) {
			if ui.gif_tab || ui.sticker_tab {
				ui.gif_tab = false
				ui.sticker_tab = false
				clear(&ui.picker_filter)
				ui.picker_selection = {}
			}
			return
		}
		if clicked_indexed("PickerGifs", 0) {
			ui.gif_tab = true; ui.sticker_tab = false; clear(&ui.picker_filter)
			gif_open(ui); return
		}
		if ui.gif_tab {handle_gif_picker(ui, client); return}
		if ui.sticker_tab {handle_sticker_picker(ui, client); return}
	}
	if ui.picker_mode == .Group_Image && handle_emoji_mix(ui, client) {
		return
	}
	if clicked("PickerClear") {
		ed_set(ui, &ui.picker_filter, "")
		ui.picker_selection = {}
		if ui.focus == .Picker {
			text_field_live = true
			if touch_field.id != 0 {touch_field = nendo.id("PickerSearchRow")}
		}
		return
	}
	category := -1
	if ui.picker_reveal &&
	   (ui.picker_pack == 0 || ui.picker_custom_revision == ui.picker_pack_revision) {
		selected :=
			ui.picker_pack == 0 ? int(ui.picker_group) : len(PICKER_CATEGORIES) + ui.picker_pack - 1
		ui.picker_reveal = !picker_reveal_category(selected)
	}
	pressed := mouse_pressed()
	released := mouse_released() && !rl.IsMouseButtonDown(.LEFT)
	if pressed {ui.picker_pressed_category = {}}
	step := len(rl.Preedit()) == 0 ? tab_step() : 0
	if step != 0 {
		packs := len(picker_emoji_packs)
		at := int(ui.picker_group)
		if ui.picker_pack != 0 {
			at = PICKER_PACK_START + ui.picker_pack - 1
		} else if at >= PICKER_PACK_START {
			at += packs
		}
		at = (at + step) %% (len(PICKER_CATEGORIES) + packs)
		category = picker_category_at(at, packs)
	} else if pressed || released {
		for index in 0 ..< len(PICKER_CATEGORIES) + len(picker_emoji_packs) {
			id := nendo.id("PickerCategory", u32(index))
			if !nendo.pointer_over(id) {continue}
			if pressed && released && !forced_press && id != ui.picker_batched_category {return}
			if pressed {
				ui.picker_pressed_category = id
				ui.picker_press_revision = ui.picker_hit_revision
			}
			if !released {break}
			if id != ui.picker_pressed_category ||
			   ui.picker_press_revision != ui.picker_hit_revision {return}
			category = index
			break
		}
	}
	if released {ui.picker_pressed_category = {}}
	if category >= 0 {
		group, pack, revision := Emoji_Group.Custom, 0, u64(0)
		if category < len(PICKER_CATEGORIES) {
			group = Emoji_Group(category)
		} else {
			pack, revision = category - len(PICKER_CATEGORIES) + 1, ui.picker_hit_revision
			if picker_pack_at(pack, revision) == nil {return}
		}
		if group != ui.picker_group ||
		   pack != ui.picker_pack ||
		   revision != ui.picker_pack_revision {
			ui.picker_browse_scroll = {}
			if scroll := nendo.scroll(nendo.id("PickerGrid")); scroll.found {scroll.position.y = 0}
			if scroll := nendo.scroll(nendo.id("PkCustomRow"));
			   scroll.found {scroll.position.x = 0}
		}
		ui.picker_group, ui.picker_pack, ui.picker_pack_revision = group, pack, revision
		ed_set(ui, &ui.picker_filter, "")
		ui.picker_selection = {}
		if step != 0 {
			ui.focus = .Picker
			touch_field = {}
			ui.picker_reveal = !picker_reveal_category(category)
		} else if tap_size() {ui.focus = .Compose; touch_field = {}}
		scroll_residual = {}
		if fling_id.id == nendo.id("PickerGrid").id {fling_vel = {}}
		return
	}
	searching := ui.focus == .Picker
	before := nendo.id(picker_query(ui)).id
	selection := ui.ed.selection
	has_selection := ui.ed_target == &ui.picker_filter
	if searching {
		edit_text(ui, &ui.picker_filter)
	}
	if field_mouse(ui, &ui.picker_filter, "PickerSearch") {
		ui.focus = .Picker
		ui.picker_selection = {}
		return
	}
	keyboard := false
	if searching {
		if before != nendo.id(picker_query(ui)).id {return}
		if handle_picker_keys(ui) {
			if has_selection {ui.ed.selection = selection}
			return
		}
		keyboard = ui.picker_selection.id != 0 && rl.IsKeyPressed(.ENTER) && len(rl.Preedit()) == 0
	}
	if !keyboard && !mouse_released() {
		return
	}
	if !keyboard && nendo.pointer_over(nendo.id("PickerSearch")) {
		return
	}
	for recent, i in ui.prefs.recent_emoji {
		if !keyboard && nendo.pointer_over(nendo.id("PkRecent", u32(i))) {
			pick_emoji(ui, client, recent)
			return
		}
	}
	custom, revision := picker_custom_matches(ui)
	if revision == ui.picker_hit_revision {
		for entry in custom {
			id := nendo.id("PkCustom", entry.slot)
			if keyboard ? id == ui.picker_selection && picker_custom_tex(entry.slot).tex != nil : nendo.pointer_over(id) {
				pick_emoji(ui, client, fmt.tprintf(":%s:", entry.code))
				return
			}
		}
	}
	for index in picker_matches(ui) {
		id := nendo.id("PkCell", u32(index))
		if keyboard ? id == ui.picker_selection : nendo.pointer_over(id) {
			pick_emoji(ui, client, emoji_catalog[index].emoji)
			return
		}
	}
	if !keyboard && !nendo.pointer_over(nendo.id("PickerPanel")) {
		close_picker(ui)
	}
}

@(private = "file")
picker_reveal_category :: proc(category: int) -> bool {
	rail := nendo.element(nendo.id("PickerCategories"))
	chip := nendo.element(nendo.id("PickerCategory", u32(category)))
	view := nendo.scroll(nendo.id("PickerCategories"))
	if !rail.found || !chip.found || !view.found {return false}
	if single_pane() {
		x := chip.rect.x - rail.rect.x - view.clip.offset.x
		view.position.x = -clamp(
			-view.position.x,
			max(0, x + chip.rect.width - view.viewport.width),
			max(0, x),
		)
	} else {
		reveal_scroll_span(
			view,
			max(0, chip.rect.y - rail.rect.y - view.clip.offset.y),
			chip.rect.height,
		)
	}
	if fling_id.id == nendo.id("PickerCategories").id {fling_vel = {}}
	return true
}

@(private = "file")
handle_picker_keys :: proc(ui: ^Ui_State) -> bool {
	if len(rl.Preedit()) != 0 {return false}
	down, up := key_hit(.DOWN), key_hit(.UP)
	left, right := key_hit(.LEFT), key_hit(.RIGHT)
	if !down && (ui.picker_selection.id == 0 || !(up || left || right)) {return false}
	custom, revision := picker_custom_matches(ui)
	matches := picker_matches(ui)
	count := len(custom) + len(matches)
	if count == 0 {return false}
	at := -1
	switch ui.picker_selection.label {
	case "PkCustom":
		if revision == ui.picker_hit_revision {
			for entry, i in custom {
				if entry.slot == ui.picker_selection.offset {at = i; break}
			}
		}
		if at < 0 {
			ui.picker_selection = {}
			return true
		}
	case "PkCell":
		for index, i in matches {
			if index == int(ui.picker_selection.offset) {at = len(custom) + i; break}
		}
	}
	cols := max(ui.picker_columns, 1)
	shelf := picker_query(ui) != "" ? len(custom) : 0
	switch {
	case at < 0:
		at = 0
	case down && at < shelf && len(matches) != 0:
		at = shelf + min(at, min(cols, len(matches)) - 1)
	case up && at < shelf:
		at = -1
	case up && at < shelf + cols:
		at = shelf == 0 ? -1 : min(at - shelf, shelf - 1)
	case down && at >= shelf:
		at += cols
	case up:
		at -= cols
	case left:
		at = max(0, at - 1)
	case right:
		at += 1
	}
	at = clamp(at, -1, count - 1)
	if at < 0 {
		ui.picker_selection = {}
		return true
	}
	ui.picker_selection =
		at < len(custom) ? nendo.id("PkCustom", custom[at].slot) : nendo.id("PkCell", u32(matches[at - len(custom)]))
	grid := nendo.id("PickerGrid")
	if view := nendo.scroll(grid); view.found {
		side := picker_side()
		step := side + f32(PICKER_GAP)
		prefix := nendo.element(nendo.id("PickerBrowseHead")).rect.height
		if prefix > 0 {prefix += f32(PICKER_GAP)}
		if at < shelf {
			if row := nendo.scroll(nendo.id("PkCustomRow")); row.found {
				x := f32(at) * step
				row.position.x = -clamp(-row.position.x, max(0, x + side - row.viewport.width), x)
			}
		} else {
			if shelf != 0 {prefix += step}
			prefix += f32((at - shelf) / cols) * step
		}
		reveal_scroll_span(view, prefix, side)
		scroll_residual = {}
		if fling_id.id == grid.id {fling_vel = {}}
	}
	return true
}

@(private)
context_message :: proc(ui: ^Ui_State) -> ^Msg_Ui {
	for &msg in ui.messages {
		if msg.id == ui.ctx_message &&
		   msg.group == ui.ctx_group &&
		   message_menu_allowed(ui, msg) {return &msg}
	}
	return nil
}

@(private)
close_msg_menu :: proc(ui: ^Ui_State) {
	ui.ctx_open = false
	delete(ui.ctx_message); delete(ui.ctx_group)
	ui.ctx_message, ui.ctx_group = "", ""
	clear(&ui.ctx_items)
	ui.ctx_focus, ui.ctx_return = 0, {}
}

@(private)
handle_ctx_menu :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	msg := context_message(ui)
	if ui.selected < 0 || ui.selected >= len(ui.chats) || msg == nil {
		// The menu owned this press. Keep the release out of the page even
		// when a timeline update has removed the menu from the layout.
		if !rl.IsMouseButtonDown(.LEFT) {
			ui.timeline_focus = {
				id = nendo.id("Timeline"),
			}
			close_msg_menu(ui)
		}
		return
	}
	menu := nendo.id("CtxMenu")
	if rl.IsKeyPressed(.ESCAPE) || (rl.IsMouseButtonPressed(.RIGHT) && !nendo.pointer_over(menu)) {
		restore_timeline_focus(ui, ui.ctx_return)
		close_msg_menu(ui)
		return
	}
	move := rl.IsKeyPressed(.DOWN) ? 1 : rl.IsKeyPressed(.UP) ? -1 : tab_step()
	if move != 0 && len(ui.ctx_items) > 0 {
		index := move > 0 ? -1 : len(ui.ctx_items)
		for id, i in ui.ctx_items {if id.id == ui.ctx_focus {index = i; break}}
		id := ui.ctx_items[(index + move + len(ui.ctx_items)) % len(ui.ctx_items)]
		ui.ctx_focus = id.id
		scroll_into_view(menu, id)
		strip := nendo.id("CtxStrip")
		if scroll := nendo.scroll(strip); scroll.found {
			view, box := nendo.element(strip).rect, nendo.element(id).rect
			if box.y >= view.y && box.y < view.y + view.height {
				scroll.position.x -= clamp(
					0,
					box.x + box.width - view.x - view.width,
					box.x - view.x,
				)
			}
		}
		return
	}
	key := rl.IsKeyPressed(.ENTER) || rl.IsKeyPressed(.SPACE)
	if !key && !mouse_released() {return}
	if !key && menu_keep(menu) {return}
	item: nendo.Id
	for id in ui.ctx_items {
		if key ? id.id == ui.ctx_focus : (id == menu_press && nendo.pointer_over(id)) {
			item = id
			break
		}
	}
	if !key &&
	   item.id != 0 &&
	   rl.IsMouseButtonPressed(.LEFT) &&
	   rl.IsMouseButtonReleased(.LEFT) &&
	   !forced_press &&
	   !forced_release {
		press, release := rl.GetLeftClickPoints()
		box := nendo.element(item).rect
		if !pointer_in_bounds(box, {press.x / UI_ZOOM, press.y / UI_ZOOM}) ||
		   !pointer_in_bounds(box, {release.x / UI_ZOOM, release.y / UI_ZOOM}) {return}
	}
	if key && item.id == 0 {return}
	return_to := ui.ctx_return
	if item == nendo.id("CtxDetails") && !msg.deleted {
		ui.message_details = {ui.ctx_message, ui.ctx_group, return_to}
		ui.ctx_message, ui.ctx_group = "", ""
		close_msg_menu(ui)
		ui.timeline_focus = {}
		kb_focus = "MessageDetailsClose"
		return
	}
	close_msg_menu(ui)
	if item == nendo.id("CtxViewReactions") &&
	   !msg.deleted &&
	   has_reaction_senders(msg.reactions[:]) {
		reaction_modal_open(ui, msg.id, return_to, msg.group)
		return
	}
	if item.id != 0 && activate_ctx_item(ui, client, msg^, item) {
		ui.timeline_focus = {}
	} else {
		restore_timeline_focus(ui, return_to)
	}
}

// True when the action gives input to another surface.
@(private = "file")
activate_ctx_item :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	msg: Msg_Ui,
	item: nendo.Id,
) -> bool {
	read_only :=
		message_group_reinitialized(ui, msg.group) ||
		(ui.selected >= 0 && ui.chats[ui.selected].archived)

	for emoji, i in ui.prefs.quick_reactions {
		if !read_only && item == nendo.id("CtxQuick", u32(i)) {
			message_op(ui, client, .React, msg.id, emoji, msg.group)
			return false
		}
	}
	if !read_only && item == nendo.id("CtxReply") {
		start_reply(ui, msg)
		return true
	}
	if item == nendo.id("CtxPin") {
		message_pin_toggle(ui, msg)
		return false
	}
	if item == nendo.id("CtxThread") &&
	   (msg.id != thread_cur(ui) || msg.group != thread_source(ui)) {
		thread_push(ui, msg.id, msg.group)
		return true
	}
	for slot, i in msg.attachments {
		if slot.state == .Rejected {
			continue
		}
		if item == nendo.id(fmt.tprintf("CtxSave%d", i)) {
			start_att_save(ui, client, {msg.group, msg.id, i, slot.name})
			return false
		}
	}
	if item == nendo.id("CtxCopy") {
		copy_text(ui, msg.body, tr("Message copied"))
		return false
	}
	if item == nendo.id("CtxCopyLink") {
		copy_text(ui, message_link(msg).url, tr("Link copied"))
		return false
	}
	if item == nendo.id("CtxOpenLink") {
		link := message_link(msg)
		activate_link(ui, client, link.url, link.policy)
		return true
	}
	if TTS_AVAILABLE && ui.prefs.tts_enabled {
		if item == nendo.id("CtxAutoRead") {
			key := draft_key(ui.account_ref, msg.group)
			if key != "" {
				enabled := !tts_auto(ui, msg.group)
				owned, _ := delete_key(&ui.prefs.tts_chats, key)
				delete(owned)
				if enabled != ui.prefs.tts_auto {
					ui.prefs.tts_chats[strings.clone(key)] = enabled
				}
				save_settings(ui)
			}
			return false
		}
		if item == nendo.id("CtxRead") ||
		   item == nendo.id("CtxReadFrom") ||
		   item == nendo.id("CtxQueue") {
			tts_add(
				ui,
				msg.body,
				queue = item == nendo.id("CtxQueue"),
				choose = item == nendo.id("CtxReadFrom"),
			)
			return false
		}
	}
	if item == nendo.id("CtxTranslate") {
		ui.translation.paused = false
		translation_request(ui, msg)
		return false
	}
	if !read_only && message_can_edit(msg) && item == nendo.id("CtxEdit") {
		start_edit(ui, msg)
		return true
	}
	if !read_only && msg.mine && item == nendo.id("CtxDelAll") {
		confirm_ask(ui, .Delete_All, msg.id, msg_preview(msg), source_group = msg.group)
		return true
	}
	if !read_only && item == nendo.id("CtxDelMe") {
		confirm_ask(ui, .Delete_Me, msg.id, msg_preview(msg), source_group = msg.group)
		return true
	}
	if ui.prefs.dev_mode && item == nendo.id("CtxRaw") {
		delete(ui.raw_json)
		if record := timeline_record(msg.group, msg.id); record != nil {
			ui.raw_json = record_json(record)
		} else {
			ui.raw_json = fmt.aprintf(tr("No record with id %s in this chat's window."), msg.id)
		}
		ui.raw_open = true
		return true
	}
	if !read_only && (item == nendo.id("CtxReact") || item == nendo.id("CtxQuickPlus")) {
		open_picker(ui, msg.id, msg.group)
		return true
	}
	if item == nendo.id("CtxForward") {
		ui.fwd_open = true
		ui.fwd_kind = .Message
		delete(ui.fwd_msg)
		delete(ui.fwd_source)
		ui.fwd_msg = strings.clone(msg.id)
		ui.fwd_source = strings.clone(message_group(ui, msg.group))
		clear(&ui.fwd_filter)
		ui.focus = .Fwd
		return true
	}
	return false
}

// Reply and Edit hand text entry to the user, so both focus the composer.
@(private)
start_reply :: proc(ui: ^Ui_State, msg: Msg_Ui) {
	clear_reply(ui)
	ui.reply_revision += 1
	ui.replying, ui.replying_group = strings.clone(msg.id), strings.clone(msg.group)
	if quick_react_draft(ui) {quick_react_pin(ui, msg.id, msg.group)}
	ui.reply_hint = fmt.aprintf("%s: %s", msg.sender, msg_preview(msg))
	ui.focus = .Compose
}

@(private)
clear_reply :: proc(ui: ^Ui_State) {
	delete(ui.replying); delete(ui.replying_group); delete(ui.reply_hint)
	ui.replying, ui.replying_group, ui.reply_hint = "", "", ""
}

@(private)
clear_edit_target :: proc(ui: ^Ui_State) {
	delete(ui.editing); delete(ui.editing_group)
	ui.editing, ui.editing_group = "", ""
}

@(private)
set_edit_target :: proc(ui: ^Ui_State, msg: Msg_Ui) {
	clear_edit_target(ui)
	ui.editing, ui.editing_group = strings.clone(msg.id), strings.clone(msg.group)
}

@(private = "file")
start_edit :: proc(ui: ^Ui_State, msg: Msg_Ui) {
	if !message_can_edit(msg) {return}
	poll_close(ui)
	timestamp_picker_close(ui)
	stash_draft(ui) // the edit borrows the composer; keep the draft
	ed_set(ui, &ui.compose, msg.body)
	set_edit_target(ui, msg)
	ui.focus = .Compose
}

// Leave the edit and bring back the draft it borrowed the composer from.
@(private = "file")
cancel_edit :: proc(ui: ^Ui_State) {
	timestamp_picker_close(ui)
	clear_edit_target(ui)
	ed_set(ui, &ui.compose, ui.drafts[draft_key(ui.account_ref, ui.chats[ui.selected].group_id)])
}

@(private)
close_reinitialized_composer :: proc(ui: ^Ui_State) {
	read_only := composer_reinitialized(ui)
	if ui.picker_open && ui.picker_mode == .Message {
		picker_read_only := read_only
		if ui.picker_target != "" {
			picker_read_only = message_group_reinitialized(ui, ui.picker_target_group)
		}
		if picker_read_only {close_picker(ui)}
	}
	reply_closed := ui.replying != "" && message_group_reinitialized(ui, ui.replying_group)
	if reply_closed {
		clear_reply(ui)
		quick_react_new_route(ui)
	}
	if read_only || reply_closed {
		composer_cancel_press(ui)
		if ui.confirm.kind == .Say_GM {confirm_close(ui)}
	}
	if !read_only {return}
	poll_close(ui)
	timestamp_picker_close(ui)
	if ui.editing != "" {cancel_edit(ui)}
	if ui.location_open {geo_picker_close(ui)}
	if voice_active() {voice_cancel()}
	if ui.stt.file != nil && ui.stt.message == "" {stt_stop(ui)}
	ui.compose_more, ui.fx_open = false, false
	ui.mention_active, ui.shortcode_active = false, false
	ui.slash = {}
	if ui.focus == .Compose {
		touch_field = {}
		compose_keyboard = false
	}
}

// Stash the composer as the selected chat's draft (whitespace-only
// drops it). Skipped while an edit borrows the composer, so edit text
// never masquerades as a draft.
stash_draft :: proc(ui: ^Ui_State) {
	if ui.selected < 0 || len(ui.editing) > 0 || account_revoked(ui, ui.account_ref) {
		return
	}
	key := draft_key(ui.account_ref, ui.chats[ui.selected].group_id)
	if key == "" {return}
	body := string(ui.compose[:])
	if len(strings.trim_space(body)) == 0 {
		draft_delete(ui, key)
		return
	}
	if old, found := ui.drafts[key]; found {
		if old == body {return}
		delete(old)
	} else {
		key = strings.clone(key)
	}
	ui.drafts[key] = strings.clone(body)
}

// Park the composer's staged files under the selected chat, the
// attachment counterpart of stash_draft.
@(private)
stash_staged :: proc(ui: ^Ui_State) {
	if len(ui.staged) == 0 || account_revoked(ui, ui.account_ref) {return}
	group := ui.prefs.last_chat
	if ui.selected >= 0 {
		group = ui.chats[ui.selected].group_id
	} else if !conversation_deleting(ui.account_ref, group) {
		return
	}
	key := draft_key(ui.account_ref, group)
	if key == "" {return}
	if old, found := ui.staged_drafts[key];
	   found {staged_files_free(old)} else {key = strings.clone(key)}
	ui.staged_drafts[key] = ui.staged
	ui.staged = {}
}

@(private)
Msg_Menu_Origin :: enum {
	Pointer,
	Button,
	Keyboard,
}

@(private)
open_msg_menu :: proc(ui: ^Ui_State, message: string, origin: Msg_Menu_Origin, group := "") {
	close_msg_menu(ui)
	menu_press = {}
	fan_cancel()
	scroll_residual = {}
	timeline := nendo.id("Timeline")
	cancel_drag_scroll(timeline)
	if scroll_drag.container == timeline.id {scroll_drag.cancelled = true}
	for name in ([2]string{"CtxMenu", "CtxStrip"}) {
		if scroll := nendo.scroll(nendo.id(name)); scroll.found {scroll.position^ = {}}
	}
	ui.compose_more = false
	ui.ctx_open = true
	ui.ctx_message = strings.clone(message)
	ui.ctx_group = strings.clone(group)
	ui.ctx_keyboard = origin == .Keyboard
	ui.ctx_return = {
		id = message_more_id(message, group),
	}
	if origin == .Keyboard {ui.ctx_return = ui.timeline_focus}
	at := nendo.pointer().position
	if origin != .Pointer {
		if box := nendo.element(ui.ctx_return.id); box.found {
			at = {box.rect.x, box.rect.y + box.rect.height + 4}
		}
	}
	ui.ctx_x, ui.ctx_y = at.x, at.y
}

// Forget the selected chat's persisted draft (it was sent or cleared),
// so it can't resurrect on the next switch back or restart.
drop_draft :: proc(ui: ^Ui_State) {
	if ui.selected < 0 {
		return
	}
	key := draft_key(ui.account_ref, ui.chats[ui.selected].group_id)
	if draft_delete(ui, key) {
		save_settings(ui)
	}
}

// Select a chat, load its timeline, and clear the unread badge by
// marking the newest message read.
select_chat :: proc(ui: ^Ui_State, client: ^marmot.Client, requested_index: int) {
	inbox_cursor_clear(ui)
	ui.archive_return_to_folder = false
	close_msg_menu(ui)
	switching := ui.selected != requested_index
	if switching {
		ui.exhausted_pin = {}
		reading_remember(ui)
		voice_cancel()
		oota_cancel()
	}
	if ui.location_open {geo_picker_close(ui)}
	if ui.photo.kind == .Group {photo_cancel(ui)}
	index := requested_index
	ui.gs_jump_pending = false
	ui.nip05_ticket = 0
	stash_draft(ui)
	stash_staged(ui)
	thread_clear(ui) // thread roots belong to the chat being left
	clear_reply(ui)
	jump_clear(ui)
	#reverse for chat, i in ui.chats {
		if !chat.search_only || i == index {continue}
		append(&retired_chats, chat)
		ordered_remove(&ui.chats, i)
		if i < index {index -= 1}
	}
	ui.selected = index
	ui.timeline_focus = {}
	ui.timeline_retry_back = {}
	ui.timeline_press = {}
	key := draft_key(ui.account_ref, ui.chats[index].group_id)
	ui.staged = staged_draft_take(ui, key)
	ui.search_open = false
	close_group_info(ui)
	ui.group_files_open = false
	ui.compose_more, ui.fx_open = false, false
	ui.slash = {}
	// The header count and @-mention list share the asynchronous roster.
	members_clear(ui)
	if client != nil && !chat_is_dm(ui.chats[index]) {load_members(client, ui)}
	ui.focus = .Compose
	// Restore this chat's saved draft (empty if none). A switch also
	// abandons any in-progress edit; it targeted the old chat.
	clear_edit_target(ui)
	ed_set(ui, &ui.compose, ui.drafts[key])
	// Snapshot the NEW MESSAGES anchor now: the mark-as-read below
	// clears the row's first_unread on the chat-list reload.
	delete(ui.unread_mark_id)
	ui.unread_mark_id = strings.clone(ui.chats[index].first_unread)
	// Reselecting an already loaded chat needs no synchronous re-projection.
	if client != nil && (!timeline_scope(ui, "") || thread.is_done(timeline_job.worker)) {
		timeline_start(client, ui, "")
	}
	if !ui.timeline_loading {edit_restore(ui)}

	// Remember for "Restore last selected chat on launch".
	if ui.prefs.last_chat != ui.chats[index].group_id {
		delete(ui.prefs.last_chat)
		ui.prefs.last_chat = strings.clone(ui.chats[index].group_id)
		ui.settings_dirty = true
	}

	if !ui.timeline_loading {timeline_mark_read(ui)}
	if switching {reading_restore(ui)}
}

// Show one page of the selected chat's group info, closing whatever pane
// it replaces. Focus lands in that page's text box, so typing goes there.
open_group_info :: proc(ui: ^Ui_State, client: ^marmot.Client, tab: Info_Tab) {
	if ui.selected < 0 ||
	   ui.selected >= len(ui.chats) ||
	   chat_holds_media(ui.chats[ui.selected]) {return}
	dm := selected_chat_is_dm(ui)
	ui.group_files_open = false
	if !ui.show_members {
		load_members(client, ui)
	}
	if !dm && tab == .Settings && (!ui.show_members || ui.info_tab != .Settings) {
		ed_set(ui, &ui.rename_input, ui.chats[ui.selected].title)
	}
	ui.show_members = true
	ui.info_tab = dm ? .Settings : tab
	activation_refresh(ui)
	ui.focus = dm || rl.HasTouch() ? .Compose : tab == .Members ? .Invite : .Rename
	ui.desc_editing = false
	ui.gpic_menu_open = false
	ui.member_menu = -1
	ui.member_nick = -1
	if data := nendo.scroll(nendo.id("MembersScroll")); data.found {
		data.position.y = 0
	}
}

// Back to the conversation from either group info page.
close_group_info :: proc(ui: ^Ui_State) {
	member_list_cancel()
	activation_reset(ui)
	group_relays_clear(ui)
	ui.show_members = false
	ui.nip05_ticket = 0
	ui.desc_editing = false
	ui.gpic_menu_open = false
	ui.member_menu = -1
	ui.member_nick = -1
	ui.focus = .Compose
}

@(private)
park_conversation :: proc(ui: ^Ui_State) {
	stash_draft(ui)
	stash_staged(ui)
	if ui.location_open {geo_picker_close(ui)}
	ui.selected = -1
	ui.group_files_open = false
	close_group_info(ui)
}

// Select the chat with this group id. False when it isn't in the rail.
select_by_id :: proc(ui: ^Ui_State, client: ^marmot.Client, group_id: string) -> bool {
	if notes_unverified(ui, group_id) {return false}
	group_id := notes_destination(ui, group_id)
	if group_id != "" && group_id == ui.notes_primary {gs_keep_open_chat(ui, group_id)}
	for chat, i in ui.chats {
		if chat.group_id == group_id {
			select_chat(ui, client, i)
			return true
		}
	}
	return false
}


@(private)
nc_contacts_free :: proc(rows: ^[dynamic]Contact_Ui) {
	for contact in rows {
		delete(contact.id_hex); delete(contact.name); delete(contact.npub); delete(contact.pic_url)
		for group in contact.groups {delete(group.id); delete(group.title)}
		delete(contact.groups)
	}
	delete(rows^)
	rows^ = {}
}

@(private)
open_new_chat :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.new_chat_open {close_new_chat(ui)}
	ui.new_chat_open = true
	ui.nc_page = .Contacts
	ui.focus = .NC_Search
	ui.nc_contact_sel = 0
	clear(&ui.nc_search)
	ed_set(ui, &ui.nc_name, "")
	ed_set(ui, &ui.nc_description, "")
	ed_set(ui, &ui.nc_member, "")
	ui.nc_retention = ui.prefs.default_retention[ui.account_ref]
	nc_members_clear(ui)
	nc_contacts_free(&ui.nc_contacts)
	job := account_job_new(ui, client, .Read_Contacts)
	account_job_start(job)
}

// The picker includes people from existing conversations as well as follows.
@(private)
nc_add_chat_peers :: proc(ui: ^Ui_State, client: ^marmot.Client, known: map[string][]string) {
	peers := make(map[string]bool, context.temp_allocator)
	for contact in ui.nc_contacts {peers[contact.id_hex] = true}
	for chat in ui.chats {
		members := known[chat.group_id]
		for peer in members {
			if peer == ui.account_ref || peer == "" || peers[peer] {continue}
			peers[peer] = true
			info := profile_info(client, peer)
			append(
				&ui.nc_contacts,
				Contact_Ui {
					id_hex = strings.clone(peer),
					name = strings.clone(dm_title(client, peer)),
					npub = hex_npub(peer),
					pic_url = strings.clone(info.pic_url),
				},
			)
		}
		peer := chat.peer_hex
		if peer == "" || peer == ui.account_ref || peers[peer] {continue}
		peers[peer] = true
		info := profile_info(client, peer)
		append(
			&ui.nc_contacts,
			Contact_Ui {
				id_hex = strings.clone(peer),
				name = strings.clone(dm_title(client, peer)),
				npub = hex_npub(peer),
				pic_url = strings.clone(info.pic_url),
			},
		)
	}
}

@(private)
existing_dm :: proc(ui: ^Ui_State, peer: string) -> int {
	for chat, i in ui.chats {
		if chat_is_dm(chat) && strings.equal_fold(chat.peer_hex, peer) {return i}
	}
	return -1
}

@(private)
open_existing_dm :: proc(ui: ^Ui_State, client: ^marmot.Client, peer: string) -> bool {
	if index := existing_dm(ui, peer); index >= 0 {
		close_new_chat(ui)
		select_chat(ui, client, index)
		ui.page = .Chats
		return true
	}
	for chat, i in ui.archived {
		if !chat_is_dm(chat) || !strings.equal_fold(chat.peer_hex, peer) {continue}
		close_new_chat(ui)
		select_archived_chat(ui, client, i, from_folder = false)
		return true
	}
	return false
}

@(private)
nc_members_clear :: proc(ui: ^Ui_State) {
	for member in ui.nc_members {delete(member.hex); delete(member.label); delete(member.pic_url)}
	delete(ui.nc_members)
	ui.nc_members = {}
}

@(private)
nc_member_add :: proc(ui: ^Ui_State, hex: string, label := "", pic_url := "") {
	if hex == "" || strings.equal_fold(hex, ui.account_ref) {return}
	for member in ui.nc_members {
		if strings.equal_fold(member.hex, hex) {return}
	}
	append(
		&ui.nc_members,
		Nc_Member {
			hex = strings.to_lower(hex),
			label = strings.clone(label != "" ? label : sender_label(hex)),
			pic_url = strings.clone(pic_url),
		},
	)
}

@(private)
nc_group_targets :: proc(ui: ^Ui_State) -> string {
	targets := strings.builder_make(context.temp_allocator)
	for member, i in ui.nc_members {
		if i > 0 {strings.write_byte(&targets, '\n')}
		strings.write_string(&targets, member.hex)
	}
	return strings.to_string(targets)
}

// The account behind a row of the combined list: matching contacts first,
// then the people the directory search found.
@(private = "file")
nc_row_hex :: proc(ui: ^Ui_State, rows: []Contact_Order, people: []int, at: int) -> string {
	if at < len(rows) {return ui.nc_contacts[rows[at].idx].id_hex}
	return ui.people.hits[people[at - len(rows)]].id_hex
}

@(private = "file")
nc_control_visible :: proc(id: nendo.Id) -> bool {
	control := nendo.element(id)
	if !control.found {return false}
	box := control.rect
	visible := true
	for container in ([2]nendo.Id{nendo.id("NCForm"), nendo.id("NewChatPane")}) {
		scroll := nendo.scroll(container)
		if !scroll.found {continue}
		view := nendo.element(container).rect
		shift := max(view.y - box.y, 0) - max(box.y + box.height - view.y - view.height, 0)
		if shift == 0 {continue}
		previous := scroll.position.y
		limit := min(view.height - scroll.content.height, 0)
		scroll.position.y = clamp(previous + shift, limit, 0)
		box.y += scroll.position.y - previous
		visible = false
	}
	return visible
}

// Contact selection and the group form share asynchronous creation.
handle_new_chat :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.nc_page == .Group &&
	   (ui.focus == .NC_Member || ui.focus == .NC_Remove) &&
	   rl.IsKeyPressed(.ESCAPE) {
		ui.focus = .NC_Name
		return
	}
	if clicked("NCCancel") || rl.IsKeyPressed(.ESCAPE) {
		close_new_chat(ui)
		return
	}
	if nc_pending_label(ui) != "" {return}
	if ui.nc_created.id != "" {
		if clicked("NCRetryOpen") || rl.IsKeyPressed(.ENTER) {
			job := account_job_new(ui, client, .Open_Chat)
			if job == nil {return}
			job.result = strings.clone(ui.nc_created.id)
			job.skipped = ui.nc_created.skipped
			job.photo_requested = ui.nc_created.photo_requested
			job.form, job.open_chat = ui.nc_page, true
			account_job_start(job)
		}
		return
	}
	if clicked("PeopleRetry") {
		people_retry(ui)
		return
	}
	if ui.focus != .NC_Remove && ui.focus != .NC_Retention {edit_text(ui, active_buf(ui))}
	address_input := ui.nc_page == .Contacts ? string(ui.nc_search[:]) : string(ui.nc_member[:])
	if address := nc_address_hex(ui, address_input); address != "" {profile_info(client, address)}

	if clicked("NCBack") {
		ui.nc_page = .Contacts
		ui.focus = .NC_Search
		return
	}
	if clicked("NCGroup") {
		ui.nc_page = .Group
		ui.focus = .NC_Name
		ui.nc_contact_sel = 0
		return
	}
	if ui.nc_page == .Contacts {
		if clicked("NCNotes") {open_notes(ui, client); return}
		if field_mouse(ui, &ui.nc_search, "NCSearch", 14) {ui.focus = .NC_Search}
		// Matching contacts, then the people the directory search found.
		rows := nc_contact_matches(ui, string(ui.nc_search[:]))
		people := people_rows(ui, rows)
		count := len(rows) + len(people)
		// A pasted key with no matching contact starts a chat with that person.
		if address := nc_address_hex(ui, string(ui.nc_search[:]));
		   address != "" &&
		   len(rows) == 0 &&
		   (clicked("NCStartAddress") || rl.IsKeyPressed(.ENTER)) {
			new_chat_create_and_open(ui, client, "", address)
			return
		}
		if rl.IsKeyPressed(.UP) || rl.IsKeyPressed(.DOWN) || rl.IsKeyPressed(.ENTER) {
			if count == 0 {return}
			step := rl.IsKeyPressed(.UP) ? -1 : rl.IsKeyPressed(.DOWN) ? 1 : 0
			ui.nc_contact_sel = clamp(ui.nc_contact_sel + step, 0, count - 1)
			if rl.IsKeyPressed(.ENTER) {
				new_chat_create_and_open(
					ui,
					client,
					"",
					nc_row_hex(ui, rows, people, ui.nc_contact_sel),
				)
				return
			}
			if data := nendo.scroll(nendo.id("NCContacts")); data.found {
				y := f32(ui.nc_contact_sel) * NC_CONTACT_H
				top := -data.position.y
				if y < top {data.position.y = -y}
				if bottom := y + NC_CONTACT_H - data.viewport.height;
				   bottom > top {data.position.y = -bottom}
			}
		}
		if mouse_released() {
			for row in rows {
				if !nendo.pointer_over(nendo.id("NCContact", u32(row.idx))) {continue}
				new_chat_create_and_open(ui, client, "", ui.nc_contacts[row.idx].id_hex)
				return
			}
			for at in people {
				if !nendo.pointer_over(nendo.id("NCPerson", u32(at))) {continue}
				new_chat_create_and_open(ui, client, "", ui.people.hits[at].id_hex)
				return
			}
		}
		return
	}
	if field_mouse(ui, &ui.nc_member, "NCMember", 14) {
		ui.focus = .NC_Member
	}
	if field_mouse(ui, &ui.nc_name, "NCName", 14) {
		ui.focus = .NC_Name
	}
	if field_mouse(ui, &ui.nc_description, "NCDescription", 14) {
		ui.focus = .NC_Description
	}
	if step := tab_step(); step != 0 {
		desc := 2 + len(ui.nc_members)
		at := 0
		#partial switch ui.focus {
		case .NC_Member:
			at = 1
		case .NC_Remove:
			at = 2 + ui.nc_remove_focus
		case .NC_Description:
			at = desc
		case .NC_Retention:
			at = desc + 1 + ui.nc_retention_focus
		}
		at = (at + step) %% (desc + 1 + len(NC_RETENTION_KEYS))
		field := nendo.id("NCName")
		ui.focus = .NC_Name
		if at == 1 {
			ui.focus = .NC_Member
			field = nendo.id("NCMember")
		} else if at >= 2 && at < desc {
			ui.focus, ui.nc_remove_focus = .NC_Remove, at - 2
			field = nendo.id("NCMemberRemove", u32(ui.nc_remove_focus))
		} else if at == desc {
			ui.focus, field = .NC_Description, nendo.id("NCDescription")
		} else if at > desc {
			ui.focus, ui.nc_retention_focus = .NC_Retention, at - desc - 1
			field = nendo.id(NC_RETENTION_KEYS[ui.nc_retention_focus])
			reveal_retention_choice("NCRetention", field)
		}
		nc_control_visible(field)
		return
	}
	enter := rl.IsKeyPressed(.ENTER)
	for key, i in NC_RETENTION_KEYS {
		keyboard :=
			ui.focus == .NC_Retention &&
			ui.nc_retention_focus == i &&
			(enter || rl.IsKeyPressed(.SPACE))
		if !keyboard && !clicked(key) {continue}
		if keyboard && !nc_control_visible(nendo.id(key)) {return}
		ui.nc_retention = RETENTION_SECS[i]
		ui.focus, ui.nc_retention_focus = .NC_Retention, i
		return
	}
	remove := -1
	if ui.focus == .NC_Remove && (enter || rl.IsKeyPressed(.SPACE)) {
		remove = ui.nc_remove_focus
		if !nc_control_visible(nendo.id("NCMemberRemove", u32(remove))) {return}
	} else if mouse_released() {
		for _, i in ui.nc_members {
			if nendo.pointer_over(nendo.id("NCMemberRemove", u32(i))) {remove = i; break}
		}
	}
	if remove >= 0 {
		member := ui.nc_members[remove]
		delete(member.hex); delete(member.label); delete(member.pic_url)
		ordered_remove(&ui.nc_members, remove)
		if ui.focus == .NC_Remove && ui.nc_remove_focus >= len(ui.nc_members) {
			ui.focus = .NC_Member
			nc_control_visible(nendo.id("NCMember"))
		}
		return
	}
	add := clicked("NCMemberAdd")
	lookup: string
	if add || (ui.focus == .NC_Member && enter) {
		query := strings.trim_space(string(ui.nc_member[:]))
		if keys := nc_pasted_members(ui, query); len(keys) > 0 {
			for key in keys {nc_member_add(ui, key)}
			ed_set(ui, &ui.nc_member, "")
			ui.nc_contact_sel = 0
			if data := nendo.scroll(nendo.id("NCMemberOptions")); data.found {data.position.y = 0}
			ui.focus = .NC_Member
			return
		}
		if strings.contains(query, "@") && !strings.contains(query, ",") {lookup = query}
	}
	if !add &&
	   ui.focus == .NC_Member &&
	   (mouse_released() || enter || key_hit(.UP) || key_hit(.DOWN)) {
		rows, people := nc_member_rows(ui)
		count := len(rows) + len(people)
		pick := -1
		if count > 0 && (key_hit(.UP) || key_hit(.DOWN) || enter) {
			step := key_hit(.UP) ? -1 : key_hit(.DOWN) ? 1 : 0
			ui.nc_contact_sel = clamp(ui.nc_contact_sel + step, 0, count - 1)
			if data := nendo.scroll(nendo.id("NCMemberOptions")); data.found {
				y := f32(ui.nc_contact_sel) * NC_MEMBER_H
				top := -data.position.y
				visible_top := clamp(top, y + NC_MEMBER_H - data.viewport.height, y)
				data.position.y = -visible_top
				if enter && visible_top != top {return}
			}
			if enter {
				at := ui.nc_contact_sel
				row :=
					at < len(rows) ? nendo.id("NCMemberOption", u32(rows[at].idx)) : nendo.id("NCMemberPerson", u32(people[at - len(rows)]))
				if !nc_control_visible(row) {return}
				pick = at
			}
		} else if mouse_released() {
			for row, i in rows {
				if nendo.pointer_over(nendo.id("NCMemberOption", u32(row.idx))) {pick = i; break}
			}
			if pick < 0 {
				for at, i in people {
					if nendo.pointer_over(
						nendo.id("NCMemberPerson", u32(at)),
					) {pick = len(rows) + i; break}
				}
			}
		}
		if pick >= 0 {
			if pick < len(rows) {
				contact := ui.nc_contacts[rows[pick].idx]
				nc_member_add(ui, contact.id_hex, contact_label(ui, contact), contact.pic_url)
			} else {
				hit := ui.people.hits[people[pick - len(rows)]]
				nc_member_add(ui, hit.id_hex, people_label(ui, hit), hit.pic_url)
			}
			ed_set(ui, &ui.nc_member, "")
			ui.nc_contact_sel = 0
			if data := nendo.scroll(nendo.id("NCMemberOptions")); data.found {data.position.y = 0}
			return
		}
		if enter && lookup == "" {return}
		if mouse_released() &&
		   !nendo.pointer_over(nendo.id("NCMemberSearch")) &&
		   !nendo.pointer_over(nendo.id("NCMemberOptions")) {ui.focus = .NC_Name}
	}
	if lookup != "" {
		ui.nip05_ticket = spawn_op(ui, client, .Lookup_Member, lookup, "")
		return
	}
	if clicked("NCPicFile") {
		ui.picking_ncpic = true
		rl.OpenFileDialog(false)
		return
	}
	if clicked("NCPicEmoji") {
		open_emoji_mix(ui, .New_Chat)
		return
	}
	if clicked("NCPicRemove") {
		pic_draft_free(&ui.nc_pic)
		return
	}

	if clicked("NCCreate") || (enter && ui.focus != .NC_Description) {
		// A filled-in default would make every unnamed group look the same.
		name := strings.trim_space(string(ui.nc_name[:]))
		if name == "" {
			ui.focus = .NC_Name
			set_status(
				ui,
				strings.clone(tr("Couldn't create the group. Enter a name and try again.")),
				.Error,
			)
			return
		}
		if len(ui.nc_members) == 0 {return}
		new_chat_create_and_open(ui, client, name, nc_group_targets(ui))
	}
}

// Dismiss the new-chat form (Cancel, Escape, or leaving for another page).
// A create already in flight still finishes, but no longer jumps to the
// new chat, so the user stays where they went.
close_new_chat :: proc(ui: ^Ui_State) {
	for job in account_jobs {
		if job.account == ui.account_ref && job.form != nil {
			job.open_chat = false
		}
	}
	ui.nip05_ticket = 0
	nc_members_clear(ui)
	delete(ui.nc_created.id)
	ui.nc_created = {}
	pic_draft_free(&ui.nc_pic)
	ui.new_chat_open = false
	ui.focus = .Compose
}

new_chat_create_and_open :: proc(ui: ^Ui_State, client: ^marmot.Client, name, member: string) {
	if strings.trim_space(member) == "" {return}
	if name == "" {
		if !open_existing_dm(ui, client, member) {
			start_dm(ui, client, Contact_Ui{id_hex = member}, ui.nc_page)
		}
		return
	}
	job := account_job_new(ui, client, .Create_Chat); if job == nil {return}
	job.title = strings.clone(name); job.target = strings.clone(member); job.open_chat = true
	job.form = ui.nc_page
	job.description = strings.clone(strings.trim_space(string(ui.nc_description[:])))
	job.retention = ui.nc_retention
	if len(ui.nc_pic.data) > 0 {
		job.photo_requested = true
		job.pic_data = ui.nc_pic.data; job.pic_media = ui.nc_pic.media_type
		rl.UnloadImage(ui.nc_pic.image)
		ui.nc_pic = {}
	}
	account_job_start(job)
}

// Person actions only target an accepted, resolved direct-chat peer.
@(private = "file")
handle_dm_details :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	peer := chat_peer(ui)
	if peer == "" {return false}
	if clicked("DmCopyKey") {
		npub := hex_npub(peer)
		defer delete(npub)
		if npub != "" {copy_text(ui, npub, tr("Public key copied"))}
		return true
	}
	if clicked("DmAbout") {
		chat := ui.chats[ui.selected]
		open_peer(ui, client, peer, chat.title, chat.avatar_url)
		view_peer_profile(ui, client)
		return true
	}
	if clicked("DmStartGroup") {
		chat := &ui.chats[ui.selected]
		close_group_info(ui)
		open_new_chat(ui, client)
		ui.nc_page = .Group
		nc_member_add(ui, peer, chat.title, chat.avatar_url)
		ui.focus = .NC_Name
		return true
	}
	if clicked("DmAddToGroup") {
		delete(ui.fwd_msg)
		delete(ui.fwd_source)
		ui.fwd_msg = strings.clone(peer)
		ui.fwd_source = strings.clone(ui.chats[ui.selected].group_id)
		ui.fwd_kind = .Add_Member
		clear(&ui.fwd_filter)
		ui.fwd_open = true
		ui.focus = .Fwd
		return true
	}
	return false
}

@(private)
group_relay_seed :: proc(ui: ^Ui_State) -> u32 {
	seed := nendo.id(ui.account_ref, nendo.id("InfoRelayCopy").id).id
	return nendo.id(ui.chats[ui.selected].group_id, seed).id
}

// Member admin actions and the invite box.
handle_members :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	dm := selected_chat_is_dm(ui)
	admin := !dm && self_is_admin(ui, require_current = true)
	if dm && handle_dm_details(ui, client) {return}
	if dm || ui.info_tab == .Settings {
		if mouse_released() {
			for link in shared_links(ui) {
				if nendo.pointer_over(shared_link_id(link)) {
					close_group_info(ui)
					shared_link_jump(ui, link.msg)
					return
				}
			}
		}
		if ui.group_relays_status == .Failed && clicked("InfoRelaysRetry") {
			load_members(client, ui)
			return
		}
		option := disband_settings(ui)
		if (option == .Enable && clicked("EnableDisbanding")) ||
		   (option == .Disband && clicked("DisbandGroup")) {
			chat := &ui.chats[ui.selected]
			kind := option == .Enable ? Confirm_Kind.Enable_Disbanding : Confirm_Kind.Disband
			confirm_ask(ui, kind, chat.group_id, chat.title)
			return
		}
		if ui.group_relays_status == .Ready && mouse_released() {
			seed := group_relay_seed(ui)
			for url in ui.group_relays {
				if nendo.pointer_over(nendo.id(url, seed)) {
					copy_text(ui, url, tr("Copied"))
					return
				}
			}
		}
		if ui.selected >= 0 && ui.selected < len(ui.chats) && mouse_released() {
			for mode in Chat_Notify_Mode {
				if nendo.pointer_over(nendo.id("NotifyMode", u32(mode))) {
					chat_notify_mode_choose(ui, client, ui.chats[ui.selected], mode)
					return
				}
			}
		}
	}
	// Member-row nickname editor: Enter saves (empty clears), Escape
	// drops it without saving. load_members refreshes the row name.
	if !dm && ui.member_nick >= 0 && ui.member_nick < len(ui.members) {
		if clicked("MemberNickSave") || (ui.focus == .Nick && rl.IsKeyPressed(.ENTER)) {
			id := ui.members[ui.member_nick].id_hex
			nick := strings.trim_space(string(ui.nick_input[:]))
			if len(nick) == 0 {
				delete_key(&ui.nicknames, id)
			} else {
				ui.nicknames[strings.clone(id)] = strings.clone(nick)
			}
			save_settings(ui)
			ui.member_nick = -1
			ui.focus = .Compose
			load_members(client, ui)
			return
		}
		if clicked("MemberNickCancel") || rl.IsKeyPressed(.ESCAPE) {
			ui.member_nick = -1
			ui.focus = .Compose
			return
		}
	}

	// The open "⋯" menu owns the click; anything outside it closes it.
	if !dm && ui.member_menu >= 0 {
		if handle_member_menu(ui) {
			return
		}
	}

	if handle_mention(ui, client) {
		return
	}
	if handle_shortcode(ui) {
		return
	}
	if handle_hero(ui, client) {
		return
	}
	// Esc leaves the page once nothing inside it (menu, editor) took it.
	if rl.IsKeyPressed(.ESCAPE) {
		if ui.gpic_menu_open {
			ui.gpic_menu_open = false
		} else {
			close_group_info(ui)
		}
		return
	}
	if mouse_released() {
		for member, i in ui.members {
			if dm {break}
			if nendo.pointer_over(nendo.id("MemberMenuBtn", u32(i))) {
				open_member_menu(ui, i)
				return
			}
			if nendo.pointer_over(nendo.id("MemberRow", u32(i))) {
				open_peer(ui, client, member.id_hex, member.name, member.pic_url)
				return
			}
		}
		if nendo.pointer_over(nendo.id("MembersClose")) {
			close_group_info(ui)
			return
		}
	}

	if admin && field_mouse(ui, &ui.invite_input, "InviteBox") {
		ui.focus = .Invite
	}
	if !dm && ui.member_nick >= 0 && field_mouse(ui, &ui.nick_input, "MemberNickBox") {
		ui.focus = .Nick
	}
	if admin && field_mouse(ui, &ui.rename_input, "RenameBox") {
		ui.focus = .Rename
	}

	kind := conversation_exit_kind(ui)
	if kind != .None && clicked(kind == .Delete_Group ? "DeleteConversationBtn" : "LeaveBtn") {
		chat := ui.chats[ui.selected]
		confirm_ask(ui, kind, chat.group_id, chat.title)
		return
	}
	if clicked("CancelAccountDevicesWait") {
		activation_cancel_wait(ui)
		return
	}
	if clicked("RetryAccountDevices") {
		activation_refresh(ui)
		return
	}
	if clicked("EnableAccountDevices") {
		confirm_ask(ui, .Enable_Account_Devices, ui.chats[ui.selected].group_id)
		return
	}

	if admin && clicked("RenameBtn") {
		start_rename(ui, client)
		return
	}

	for key, i in DETAIL_RETENTION_KEYS {
		secs := RETENTION_SECS[i]
		if !admin || !clicked(key) || ui.group_retention == secs {
			continue
		}
		if ui.selected < 0 || ui.selected >= len(ui.chats) {
			return
		}
		// The chip stays put until the modal is confirmed. Cancel leaves
		// the timer where it was. arg is the group, idx is the seconds.
		confirm_ask(
			ui,
			.Retention,
			ui.chats[ui.selected].group_id,
			retention_text(secs),
			int(secs),
		)
		return
	}

	if clicked("ExportAttachments") {
		start_folder_export(ui, .Attachments)
		return
	}
	// Transcript exports; the save dialog picks the destination.
	if clicked("ExportHtmlBtn") {
		export_chat(ui, client, .Html)
		return
	}
	if clicked("ExportMdBtn") {
		export_chat(ui, client, .Markdown)
		return
	}
	if ui.prefs.dev_mode && clicked("CopyMembersBtn") {
		copy_member_list(ui, client)
		return
	}

	if ((clicked("InviteBtn") && len(strings.trim_space(string(ui.invite_input[:]))) > 0) ||
		   (rl.IsKeyPressed(.ENTER) && ui.focus == .Invite)) &&
	   admin {
		if ui.nip05_ticket != 0 {return}
		input := strings.trim_space(string(ui.invite_input[:]))
		if strings.contains(input, "@") {
			ui.nip05_ticket = spawn_op(ui, client, .Lookup_Member, string(ui.invite_input[:]), "")
			return
		}
		// Anything that isn't a key or link would reach MDK and come back as
		// a raw parse error, after the field was already cleared.
		member := nc_address_hex(ui, input)
		if member == "" {
			ui.focus = .Invite
			ui.banner_seen = ""
			set_status(
				ui,
				strings.clone(
					tr(
						"Couldn't invite the member. Enter a public key or verified address and try again.",
					),
				),
				.Error,
			)
			return
		}
		admin_op(ui, client, "invite", member)
		clear(&ui.invite_input)
	}
	if admin && rl.IsKeyPressed(.ENTER) && ui.focus == .Rename {
		start_rename(ui, client)
	}
}

// Admin commits are relay round trips; they run on the op worker and
// the member list reloads when drain_ops adopts the ack.
admin_op :: proc(ui: ^Ui_State, client: ^marmot.Client, op: string, member_ref: string) {
	if selected_chat_is_dm(ui) || !self_is_admin(ui) {return}
	kind: Msg_Op
	switch op {
	case "invite":
		kind = .Invite
	case "promote":
		kind = .Promote
	case "demote":
		kind = .Demote
	}
	spawn_op(ui, client, kind, member_ref, "")
}

// Optimistic rename: the rail row and header flip now, the commit runs
// on the op worker, and drain_ops re-snapshots either way. A name that
// trims to empty is refused rather than published as a blank title.
start_rename :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if selected_chat_is_dm(ui) || !self_is_admin(ui) {return}
	name := strings.trim_space(string(ui.rename_input[:]))
	if name == "" {
		ui.focus = .Rename
		set_status(
			ui,
			strings.clone(tr("Couldn't rename the group. Enter a name and try again.")),
			.Error,
		)
		return
	}
	chat := &ui.chats[ui.selected]
	delete(chat.title)
	chat.title = strings.clone(name)
	spawn_op(ui, client, .Rename, name, "")
}

Msg_Op :: enum {
	React,
	Unreact,
	Delete,
	Edit,
	History,
	Poll_Create,
	Poll_Vote,
	Retry_Convergence,
	Retention, // disappearing-timer change; the seconds ride Op_Job.secs
	Rename, // group rename; the new name rides Op_Job.target
	Invite, // member ops: the member ref rides Op_Job.target
	Remove,
	Promote,
	Demote,
	Lookup_Member,
	Enable_Account_Devices,
}

// Fire and forget onto the op worker: the round trip is a relay's
// worth of latency, and the frame must not wait for it. The local
// feedback plays now; drain_ops reloads the timeline on the ack.
message_op :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	op: Msg_Op,
	message_id: string,
	emoji: string,
	source_group: string,
) {
	group := message_group(ui, source_group)
	if group == "" || message_group_reinitialized(ui, group) {return}
	if op == .React {
		react_burst(message_id, emoji, source_group)
		react_fly(ui, message_id, emoji, source_group)
	}
	ticket := spawn_op(ui, client, op, message_id, emoji, source_group = group)
	if op == .React || op == .Unreact {
		append(
			&ui.react_pending,
			Pending_React {
				ticket = ticket,
				msg_id = strings.clone(message_id),
				group = strings.clone(source_group),
				emoji = strings.clone(emoji),
				remove = op == .Unreact,
			},
		)
		apply_pending_reacts(ui) // the ghost is on screen this frame
	}
}

// Per-chat message-body hits for the rail filter: a paged search per
// chat on a worker; the frame loop only reads cached flags.
refresh_filter_hits :: proc(client: ^marmot.Client, ui: ^Ui_State) {
	for text in ui.filter_previews {delete(text)}
	clear(&ui.filter_previews)
	resize(&ui.filter_hits, len(ui.chats))
	for &hit in ui.filter_hits {hit = false}
	search_request(ui, client, .Sidebar)
}

// Snapshot the selected chat's timeline into UI-owned strings.
