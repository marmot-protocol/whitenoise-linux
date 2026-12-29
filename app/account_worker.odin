package main

import "core:encoding/base64"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import rl "sdlrl"

import marmot "../marmot"
import "nendo"

@(private)
Account_Operation :: enum {
	Switch,
	Sign_In, // a signed-out account back on; its key is still in the vault
	Sign_Out,
	Remove,
	Wipe,
	Wipe_Unlinked,
	Profile,
	Outbox,
	Inbox,
	Relays,
	Key_Package,
	Read_Key_Packages,
	Remove_Classical_Packages,
	Follow,
	Unfollow,
	Read_Contacts,
	Read_Archived,
	Create_Chat,
	Open_Notes,
	Open_DM,
	Open_Chat,
	Accept,
	Decline,
	Archive_Chat,
	Restore_Chat,
	Undo_Archive,
	Leave,
	Delete_Conversation,
	Description,
	Enable_Disbanding,
	Disband,
	Acknowledge_Disband,
	Avatar,
}
@(private)
Sign_Out_Intent :: enum {
	User,
	Back,
}

@(private)
Account_Job :: struct {
	client:                                       ^marmot.Client,
	account, group, target, title, result, error: string,
	fields:                                       [4]string,
	description:                                  string,
	pic_data:                                     []u8,
	pic_media:                                    string,
	photo_requested:                              bool,
	local_history_only:                           bool,
	retention:                                    u64,
	opened_row:                                   ^marmot.Presented_Chat_Row,
	relays:                                       []cstring,
	kind:                                         Account_Operation,
	sign_out_intent:                              Sign_Out_Intent,
	setup:                                        []Account_Setup,
	accounts:                                     ^marmot.Account_Summary_List,
	accounts_revision:                            u64,
	accounts_read:                                bool,
	wipe_report:                                  string,
	wipe_report_error:                            bool,
	fresh, open_chat, departed:                   bool,
	kp_incomplete:                                bool,
	kp_requested, kp_quantum:                     int,
	form:                                         Maybe(Nc_Page),
	accepted:                                     u64,
	accept_status:                                marmot.Status,
	undo_serial:                                  u32,
	skipped:                                      int, // requested members the create left out
	key_rows:                                     [dynamic]Kp_Row,
	contacts:                                     [dynamic]Contact_Ui,
	chat_list:                                    Chat_List_Work,
	opening_chats:                                bool,
	worker:                                       ^thread.Thread,
	signer:                                       ^Nip46_Account,
}
@(private)
account_jobs: [dynamic]^Account_Job

// Requested accounts a create or invite left out: no usable KeyPackage,
// no inbox relay, or a lookup that didn't finish.
@(private)
members_skipped :: proc(outcomes: []marmot.Member_Resolution_Outcome) -> int {
	skipped := 0
	for outcome in outcomes {if outcome.status != .SELECTED {skipped += 1}}
	return skipped
}

@(private)
account_job_new :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	kind: Account_Operation,
	account := "",
	sign_out_intent: Sign_Out_Intent = .User,
) -> ^Account_Job {
	owner := account == "" ? ui.account_ref : account
	if client == nil || owner == "" {return nil}
	if auth_job != nil &&
	   auth_job.remote_login &&
	   auth_job.hex == owner &&
	   kind != .Wipe_Unlinked {
		set_status(ui, tr("Your previous account action is still running."), .Info)
		return nil
	}
	revoked := account_revoked(ui, owner)
	if kind == .Wipe_Unlinked {
		if !revoked {return nil}
	} else if revoked ||
	   ((kind == .Switch || kind == .Wipe) && !account_signed_in(ui, owner)) ||
	   (kind == .Sign_In && !account_signed_out(ui, owner)) {
		if kind == .Switch {devices_switch_failed(ui, owner)}
		return nil
	}
	if kind == .Switch {for item in nip46_accounts {item.switch_requested = false}}
	for job in account_jobs {
		if job.account == owner ||
		   (kind == .Switch && job.kind == .Switch) ||
		   (account_wiping(kind) && account_wiping(job.kind)) {
			// The pending row already shows the work. An Info toast would replace
			// Undo, including one about to be posted by the archive worker.
			if archive_job_kind(job.kind) || toast_undo_active(ui) {return nil}
			waiting_for_signer := job.signer != nil && !account_exit(job.kind)
			set_status(
				ui,
				waiting_for_signer ? tr("Your previous account action is still waiting. Check your signer for approval.") : tr("Your previous account action is still running."),
				.Info,
			)
			return nil
		}
	}
	signer := nip46_find(owner)
	if !account_exit(kind) &&
	   kind != .Read_Archived &&
	   !archive_job_kind(kind) &&
	   signer != nil &&
	   (signer.attach != nil || !signer.registered) {
		if kind == .Switch {signer.switch_requested = true}
		if signer.attach == nil {
			set_status(ui, tr("Allow your signer's permissions to use this account."), .Info)
			return nil
		}
		set_status(
			ui,
			tr(
				"Connecting your remote signer. Approve the connection there before using this account.",
			),
			.Info,
		)
		return nil
	}
	job := new(Account_Job)
	job.client, job.account, job.kind = client, strings.clone(owner), kind
	job.signer, job.sign_out_intent = signer, sign_out_intent
	job.accounts_revision = ui.accounts_revision
	if kind == .Open_DM || kind == .Open_Chat || kind == .Create_Chat {
		for hex in ui.blocked {job.chat_list.blocked[strings.clone(hex)] = true}
	}
	// The worker reads the account's chat list after signing in, so the
	// switch lands with its rail in one frame.
	if kind == .Switch || kind == .Sign_In {
		job.chat_list.client = client
		job.chat_list.account = strings.clone_to_cstring(owner)
		chat_list_snapshot(&job.chat_list, ui)
	}
	if account_wiping(kind) {
		label: string
		if profile := ui.devices.profiles[owner]; profile != nil {label = profile.unlink_label}
		job.title = strings.clone(label != "" ? label : account_label(ui, owner))
	}
	if ui.selected >= 0 &&
	   ui.selected < len(ui.chats) {job.group = strings.clone(ui.chats[ui.selected].group_id)}
	return job
}
@(private)
account_job_start :: proc(job: ^Account_Job) {
	if job == nil {return}
	append(&account_jobs, job)
	if job.kind == .Delete_Conversation {
		if timeline_job != nil &&
		   string(timeline_job.account) == job.account &&
		   string(timeline_job.group) == job.group {
			timeline_retire()
		}
		timeline_cache_drop(job.account, job.group)
		return
	}
	account_worker_start(job)
}

@(private)
archive_job_kind :: proc(kind: Account_Operation) -> bool {
	return kind == .Archive_Chat || kind == .Restore_Chat || kind == .Undo_Archive
}

@(private)
start_archive_job :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	group: string,
	kind: Account_Operation,
) -> bool {
	job := account_job_new(ui, client, kind)
	if job == nil {return false}
	job.signer = nil
	delete(job.group)
	job.group = strings.clone(group)
	job.open_chat = kind == .Restore_Chat && ui.page == .Chats
	// No list fetched before the write can replace its result.
	chat_list_revision += 1
	job.chat_list.client = client
	job.chat_list.account = strings.clone_to_cstring(job.account)
	job.chat_list.include_archived = true
	job.chat_list.revision = chat_list_revision
	chat_list_snapshot(&job.chat_list, ui)
	account_job_start(job)
	return true
}

@(private = "file")
account_worker_start :: proc(job: ^Account_Job) {
	job.worker = thread.create(account_worker); job.worker.data = job; thread.start(job.worker)
}

@(private)
conversation_deleting :: proc(account, group: string) -> bool {
	for job in account_jobs {
		if job.kind == .Delete_Conversation &&
		   job.account == account &&
		   job.group == group {return true}
	}
	return false
}
@(private = "file")
account_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	defer frame_wake()
	job := (^Account_Job)(t.data)
	account := strings.clone_to_cstring(job.account, context.temp_allocator)
	group := strings.clone_to_cstring(job.group, context.temp_allocator)
	target := strings.clone_to_cstring(job.target, context.temp_allocator)
	status: marmot.Status
	summary: ^marmot.Send_Summary
	switch job.kind {
	case .Read_Archived:
		chat_list_read(&job.chat_list)
		if job.chat_list.err != "" {job.error = strings.clone(job.chat_list.err)}
	case .Switch, .Sign_In:
		out: ^marmot.Account_Summary
		status = marmot.sign_in_account(job.client, account, &out)
		if out != nil {marmot.account_summary_free(out)}
		if status == .OK {
			if job.kind == .Sign_In {
				if marmot.list_accounts(job.client, &job.accounts) == .OK {
					job.setup = account_setup_read(job.client, job.accounts)
				}
				sync.atomic_store(&job.opening_chats, true)
				frame_wake()
			}
			chat_list_read(&job.chat_list)
		}
	case .Sign_Out, .Remove, .Wipe, .Wipe_Unlinked:
		account_exit_worker(job, account)
	case .Profile:
		optional :: proc(value: string) -> cstring {return(
				value == "" ? nil : strings.clone_to_cstring(value, context.temp_allocator) \
			)}
		name := strings.clone_to_cstring(job.fields[0], context.temp_allocator)
		metadata := marmot.User_Profile_Metadata {
			name         = name,
			display_name = name,
			about        = optional(job.fields[1]),
			nip05        = optional(job.fields[2]),
			lud16        = optional(job.fields[3]),
		}
		cur: ^marmot.User_Profile_Metadata
		if marmot.user_profile(job.client, account, &cur) == .OK && cur != nil {
			if cur.picture !=
			   nil {metadata.picture = strings.clone_to_cstring(string(cur.picture), context.temp_allocator)}
			if cur.banner !=
			   nil {metadata.banner = strings.clone_to_cstring(string(cur.banner), context.temp_allocator)}
			marmot.user_profile_metadata_free(cur)
		}
		out: ^marmot.User_Profile_Metadata
		status = marmot.publish_user_profile(
			job.client,
			account,
			&metadata,
			raw_data(DEFAULT_RELAYS),
			len(DEFAULT_RELAYS),
			raw_data(DEFAULT_RELAYS),
			len(DEFAULT_RELAYS),
			&out,
		)
		if out != nil {marmot.user_profile_metadata_free(out)}
	case .Outbox, .Inbox:
		out: ^marmot.Account_Relay_Lists
		if job.kind ==
		   .Outbox {status = marmot.set_account_nip65_relays(job.client, account, raw_data(job.relays), uint(len(job.relays)), raw_data(DEFAULT_RELAYS), len(DEFAULT_RELAYS), &out)} else {status = marmot.set_account_inbox_relays(job.client, account, raw_data(job.relays), uint(len(job.relays)), raw_data(DEFAULT_RELAYS), len(DEFAULT_RELAYS), &out)}
		if out != nil {marmot.account_relay_lists_free(out)}
	case .Relays:
		status = marmot.publish_relay_lists(
			job.client,
			account,
			raw_data(DEFAULT_RELAYS),
			len(DEFAULT_RELAYS),
			raw_data(DEFAULT_RELAYS),
			len(DEFAULT_RELAYS),
			nil,
			0,
		)
	case .Remove_Classical_Packages:
		remove_classical_packages(job, account)
		return
	case .Key_Package:
		// The ABI scalar is the package's byte size, despite its relay-count docs.
		status =
			job.fresh ? marmot.publish_new_key_package(job.client, account, &job.accepted) : marmot.republish_key_package(job.client, account, &job.accepted)
		if status == .OK &&
		   !kp_rows(job.client, job.account, &job.key_rows) {job.error = marmot.last_error()}
		job.accepted = 0
		for row in job.key_rows {
			if row.relay {job.accepted = max(job.accepted, u64(len(row.relay_urls)))}
		}
	case .Read_Key_Packages:
		status = .OK
		if !kp_rows(job.client, job.account, &job.key_rows) {job.error = marmot.last_error()}
	case .Follow:
		out: ^marmot.String_List
		status = marmot.follow_user(job.client, account, target, &out)
		if out != nil {marmot.string_list_free(out)}
	case .Unfollow:
		out: ^marmot.String_List
		status = marmot.unfollow_user(job.client, account, target, &out)
		if out != nil {marmot.string_list_free(out)}
	case .Enable_Disbanding, .Disband, .Acknowledge_Disband:
		disband_run(job, account, group)
		return
	case .Read_Contacts:
		// The chat picker includes both followed people and conversation peers.
		if !contacts_read(job.client, job.account, nil, &job.contacts) {
			job.error = strings.clone(tr("Couldn't load your contacts. Please try again."))
		}
		if marmot.presented_chat_list(job.client, account, true, &job.chat_list.rows) == .OK {
			chat_members_fetch(job.client, account, job.chat_list.rows, &job.chat_list.members)
		}
		status = .OK
	case .Open_DM:
		out: cstring
		options := marmot.Direct_Conversation_Options {
			disappearing_message_secs = job.retention,
		}
		status = marmot.start_direct_chat_with_options(job.client, account, target, &options, &out)
		if out != nil {job.result = strings.clone(string(out)); marmot.string_free(out)}
	case .Open_Chat:
	// The canonical id is already in job.result. Only read it below.
	case .Open_Notes:
		notes_create_or_open(job)
	case .Create_Chat:
		members := make([dynamic]cstring, context.temp_allocator)
		seen := make(map[string]bool, context.temp_allocator)
		for peer in strings.split(job.target, "\n", context.temp_allocator) {
			if peer == "" || seen[peer] {continue}
			seen[peer] = true
			append(&members, strings.clone_to_cstring(peer, context.temp_allocator))
		}
		options := marmot.Create_Group_Options {
			description               = strings.clone_to_cstring(
				job.description,
				context.temp_allocator,
			),
			disappearing_message_secs = job.retention,
		}
		image := marmot.Initial_Group_Image {
			plaintext     = raw_data(job.pic_data),
			plaintext_len = uint(len(job.pic_data)),
			media_type    = strings.clone_to_cstring(job.pic_media, context.temp_allocator),
		}
		if len(job.pic_data) > 0 {options.initial_image = &image}
		out: ^marmot.Group_Creation_Result
		status = marmot.create_group_with_options(
			job.client,
			account,
			strings.clone_to_cstring(job.title, context.temp_allocator),
			raw_data(members),
			uint(len(members)),
			&options,
			&out,
		)
		if out != nil {
			if out.group_id_hex != nil {job.result = strings.clone(string(out.group_id_hex))}
			job.skipped = members_skipped(out.member_outcomes[:out.member_outcomes_len])
			marmot.group_creation_free(out)
		}
		// With no invitable member the runtime creates nothing.
		if status == .OK && job.result == "" {
			job.error = strings.clone(
				tr(
					"Couldn't create the chat. No one you picked has a key package White Noise can use. Ask them to open White Noise, then try again.",
				),
			)
		}
	case .Accept:
		out: ^marmot.App_Group_Record
		status = marmot.accept_group_invite(job.client, account, group, &out)
		if out != nil {marmot.app_group_record_free(out)}
		job.accept_status = status
		if status == .PEER_PQ_KEY_UNCONFIRMED {return}
	case .Decline:
		out: ^marmot.Group_Invite_Decline_Result
		status = marmot.decline_group_invite(job.client, account, group, &out)
		if out != nil {marmot.group_invite_decline_result_free(out)}
	case .Archive_Chat, .Restore_Chat, .Undo_Archive:
		out: ^marmot.App_Group_Record
		archived := job.kind == .Archive_Chat
		status = marmot.set_group_archived(job.client, account, group, archived, &out)
		if out != nil {marmot.app_group_record_free(out)}
		if status == .OK {
			chat_list_read(&job.chat_list)
		} else {
			reason := marmot.last_error()
			defer delete(reason)
			job.error = fmt.aprintf(
				archived ? tr("Couldn't archive. %s") : tr("Couldn't unarchive. %s"),
				reason,
			)
		}
		return
	case .Leave:
		status = marmot.leave_group(job.client, account, group, &summary)
	case .Delete_Conversation:
		if job.local_history_only {
			// Unlike a solo reset, keep MLS state for future deliveries.
			removed: bool
			status = marmot.delete_group_local(job.client, account, group, &removed)
			if status == .OK && !removed {
				job.error = strings.clone(tr("Couldn't delete the local copy. Please try again."))
			}
			break
		}
		forgotten: bool
		status = marmot.forget_solo_group_local(job.client, account, group, &forgotten)
		if status == .OK && !forgotten {
			job.error = strings.clone(
				tr("Couldn't delete the conversation. Review its members and try again."),
			)
		}
	case .Description:
		status = marmot.update_group_profile(job.client, account, group, nil, target, &summary)
	case .Avatar:
		status = marmot.update_group_avatar_url(
			job.client,
			account,
			group,
			target,
			nil,
			nil,
			&summary,
		)
	}
	if summary != nil {marmot.send_summary_free(summary)}
	if status == .OK &&
	   (job.kind == .Open_DM || job.kind == .Open_Chat || job.kind == .Create_Chat) &&
	   job.result != "" {
		id := strings.clone_to_cstring(job.result, context.temp_allocator)
		if marmot.presented_chat_list_row(job.client, account, id, &job.opened_row) != .OK ||
		   job.opened_row == nil {
			job.error = strings.clone(tr("Couldn't open the chat. Please try again."))
		} else {
			chat_identity_member_fetch(job.client, account, job.opened_row, &job.chat_list.members)
			chat_prepare_preview(&job.chat_list, job.client, job.account, &job.opened_row.row)
		}
	}
	if status != .OK {
		reason := marmot.last_error()
		defer delete(reason)
		job.error =
			reason == "" ? strings.clone(tr("Couldn't complete your account action. Please try again.")) : fmt.aprintf(tr("Couldn't complete your account action. Please try again. (%s)"), reason)
	}
}

@(private = "file")
kp_event_suite :: proc(event: marmot.Account_Key_Package_Relay_Event, buf: []u8) -> u16 {
	id := string(event.event_id_hex)
	req := strings.clone_to_cstring(nev_request(id), context.temp_allocator)
	for relay in event.source_relays[:event.source_relays_len] {
		n := wn_ws_fetch(relay, req, raw_data(buf), uint(len(buf)), NEV_TIMEOUT_MS)
		if n <= 0 {continue}
		card := nev_parse(buf[:n], .Message, id)
		defer nev_card_free(&card)
		if card.kind != 30443 || card.pubkey != string(event.account_id_hex) {continue}
		raw := strings.clone_to_cstring(card.raw)
		defer delete(raw)
		verified: u8
		if marmot.verify_public_nostr_event_json(raw, &verified) != .OK || verified != 1 {continue}
		return kp_wire_suite(card.content)
	}
	return 0
}

@(private)
kp_wire_suite :: proc(content: string) -> u16 {
	if len(content) < 12 {return 0}
	header: [9]u8
	bytes, err := base64.decode_into_buf(header[:], content[:12], options = {.Strict})
	if err != nil || len(bytes) < 8 {return 0}
	if string(header[:6]) != "\x00\x01\x00\x05\x00\x01" {return 0}
	return u16(header[6]) << 8 | u16(header[7])
}

@(private = "file")
remove_classical_packages :: proc(job: ^Account_Job, account: cstring) {
	history: ^marmot.Account_Key_Package_Relay_Event_List
	if marmot.account_key_package_relay_events(
		   job.client,
		   account,
		   raw_data(DEFAULT_RELAYS),
		   uint(len(DEFAULT_RELAYS)),
		   &history,
	   ) !=
	   .OK {
		job.error = strings.clone(tr("Couldn't load your key packages. Please try again."))
		return
	}
	defer marmot.account_key_package_relay_event_list_free(history)

	buf := make([]u8, NEV_MAX, context.temp_allocator)
	for event in history.items[:history.len] {
		suite := kp_event_suite(event, buf)
		if suite == 0x0020 {
			job.kp_quantum += 1
			continue
		}
		if suite != 0x0001 {
			job.kp_incomplete = true
			continue
		}
		accepted: u64
		status := marmot.delete_account_key_package(
			job.client,
			account,
			event.event_id_hex,
			event.source_relays,
			event.source_relays_len,
			&accepted,
		)
		if status != .OK || accepted < u64(event.source_relays_len) {
			job.kp_incomplete = true
		}
		if status == .OK && accepted > 0 {job.kp_requested += 1}
	}
	if !kp_rows(job.client, job.account, &job.key_rows) {
		job.error = strings.clone(
			tr("Couldn't refresh your key packages after cleanup. Please try again."),
		)
	}
}

@(private)
account_exit :: proc(kind: Account_Operation) -> bool {
	return kind == .Sign_Out || kind == .Remove || account_wiping(kind)
}

@(private = "file")
account_wiping :: proc(kind: Account_Operation) -> bool {
	return kind == .Wipe || kind == .Wipe_Unlinked
}

@(private)
account_exit_confirmed :: proc(
	job: ^Account_Job,
	status: marmot.Status,
	local_completed: bool,
) -> bool {
	if local_completed || (job.kind == .Remove && status == .OK) {return true}
	if !job.accounts_read {return false}
	if job.accounts != nil {
		for row in job.accounts.items[:job.accounts.len] {
			if string(row.account_id_hex) ==
			   job.account {return job.kind == .Sign_Out && row.signed_out}
		}
	}
	return true
}

@(private = "file")
account_exit_worker :: proc(job: ^Account_Job, account: cstring) {
	if signer := job.signer; signer != nil && signer.attach != nil {
		if !signer.attach_joined {thread.join(signer.attach)}
		signer.attach_joined = true
	}

	status: marmot.Status
	local: marmot.Local_Cleanup_Report
	issues := strings.builder_make(context.temp_allocator)
	append_issue :: proc(out: ^strings.Builder, text: string) {
		if text != "" {fmt.sbprintfln(out, "%s", text)}
	}
	wipe: ^marmot.Wipe_Outcome
	signed_out: ^marmot.Sign_Out_Outcome
	attempted := true
	#partial switch job.kind {
	case .Wipe:
		status = marmot.sign_out_and_wipe(job.client, account, &wipe)
	case .Wipe_Unlinked:
		attempted = false
		status = marmot.list_accounts(job.client, &job.accounts)
		job.accounts_read = status == .OK
		if job.accounts_read && job.accounts != nil {
			for row in job.accounts.items[:job.accounts.len] {
				if string(row.account_id_hex) != job.account {continue}
				attempted = row.signed_out && row.unlinked
				break
			}
		}
		if attempted {
			marmot.account_summary_list_free(job.accounts); job.accounts = nil
			status = marmot.remove_account(job.client, account)
			local.completed = status == .OK
		} else if status == .OK {
			append_issue(&issues, tr("This profile is no longer unlinked."))
		}
	case .Sign_Out:
		delete_packages := u8(job.sign_out_intent == .User)
		status = marmot.sign_out(job.client, account, delete_packages, &signed_out)
	case .Remove:
		status = marmot.remove_account(job.client, account)
	case:
		return
	}
	if status != .OK {
		detail := marmot.last_error()
		append_issue(&issues, detail != "" ? detail : tr("Couldn't complete the account action."))
		delete(detail)
	}
	defer if wipe != nil {marmot.wipe_outcome_free(wipe)}
	defer if signed_out != nil {marmot.sign_out_outcome_free(signed_out)}

	if wipe != nil {
		local = wipe.local_cleanup
		for failure in wipe.group_leave_failures[:wipe.group_leave_failures_len] {
			fmt.sbprintfln(
				&issues,
				tr("Couldn't leave chat %s: %s"),
				string(failure.group_id_hex),
				string(failure.reason),
			)
		}
		for failure in wipe.key_package_failures[:wipe.key_package_failures_len] {
			fmt.sbprintfln(
				&issues,
				tr("Couldn't delete key package %s from relays: %s"),
				string(failure.event_id_hex),
				string(failure.reason),
			)
		}
		if wipe.siblings_not_reached {
			append_issue(&issues, tr("Other linked devices could not be reached for cleanup."))
		}
	} else if signed_out != nil {
		local = signed_out.local_cleanup
		for failure in signed_out.key_package_failures[:signed_out.key_package_failures_len] {
			fmt.sbprintfln(
				&issues,
				tr("Couldn't delete this device's key package from relays: %s"),
				string(failure.reason),
			)
		}
	}

	if attempted {job.accounts_read = marmot.list_accounts(job.client, &job.accounts) == .OK}
	if job.accounts_read {job.setup = account_setup_read(job.client, job.accounts)}
	job.departed = attempted && account_exit_confirmed(job, status, local.completed)
	if local.reason != nil && string(local.reason) != "" {
		fmt.sbprintfln(&issues, tr("Local cleanup reported a problem: %s"), string(local.reason))
	} else if (wipe != nil || signed_out != nil) && !local.completed {
		append_issue(&issues, tr("Local cleanup did not report completion."))
	}
	if !job.departed {
		append_issue(
			&issues,
			job.kind == .Sign_Out ? tr("Sign-out on this device could not be confirmed.") : tr("Removal from this device could not be confirmed."),
		)
	} else {
		if !contact_store_purge(job.account) {
			append_issue(
				&issues,
				tr("Your private contact notes and photos could not be removed from this device."),
			)
		}
		nip46_removed := vault_remove(fmt.tprintf("nip46:%s", job.account)) == .None
		if !local_signer_remove(job.account) || !nip46_removed {
			append_issue(
				&issues,
				tr("The signer record could not be removed from the encrypted vault."),
			)
		}
		if job.signer != nil {
			job.signer.registered = false
			marmot.nip46_logout(job.signer.handle)
		}
	}

	problems := strings.trim_space(strings.to_string(issues))
	if account_wiping(job.kind) {
		report := strings.builder_make(context.temp_allocator)
		if job.departed {
			fmt.sbprintfln(&report, tr("%s was removed from this device."), job.title)
		} else {
			fmt.sbprintfln(&report, tr("Profile: %s"), job.title)
		}
		if wipe != nil {
			fmt.sbprintfln(
				&report,
				tr(
					"Chats left or asked to leave: %d. Chats handed off to other linked devices: %d.",
				),
				wipe.groups_left,
				wipe.groups_left_to_siblings,
			)
			fmt.sbprintfln(&report, tr("Key packages deleted: %d."), wipe.key_packages_deleted)
		}
		append_issue(&report, problems)
		job.wipe_report = strings.clone(strings.trim_space(strings.to_string(report)))
		job.wipe_report_error = problems != ""
	} else if problems != "" {
		job.error = strings.clone(problems)
	}
}

@(private)
Account_Join :: enum {
	Pending,
	Joined,
}

@(private)
account_job_free :: proc(job: ^Account_Job, join: Account_Join = .Pending) {
	if job.worker != nil {
		if join == .Pending {thread.join(job.worker)}
		thread.destroy(job.worker)
	}
	for text in ([]string{job.account, job.group, job.target, job.title, job.description, job.result, job.error}) {delete(text)}
	delete(job.wipe_report)
	delete(job.setup, reload_allocator())
	if job.accounts != nil {marmot.account_summary_list_free(job.accounts)}
	for text in job.fields {delete(text)}
	for relay in job.relays {delete(relay)}
	kp_rows_free(&job.key_rows); delete(job.key_rows)
	nc_contacts_free(&job.contacts)
	chat_list_free(&job.chat_list)
	if job.opened_row != nil {marmot.presented_chat_row_free(job.opened_row)}
	delete(job.relays); delete(job.pic_data); free(job)
}
@(private)
account_jobs_stop :: proc() {
	for job in account_jobs {account_job_free(job)}
	delete(account_jobs); account_jobs = {}
}

@(private)
account_deletes_finish :: proc(ui: ^Ui_State) {
	#reverse for job, i in account_jobs {
		if job.kind != .Delete_Conversation {continue}
		if job.worker != nil {
			thread.join(job.worker)
			if job.error == "" {conversation_deleted_persist(ui, job)}
		}
		ordered_remove(&account_jobs, i)
		account_job_free(job, .Joined)
	}
}

@(private = "file")
account_wipe_prefs :: proc(ui: ^Ui_State, account, prefix: string) {
	pins := make([dynamic]string, context.temp_allocator)
	for key in ui.prefs.message_pins {
		if strings.has_prefix(key, prefix) {append(&pins, key)}
	}
	for key in pins {message_unpin(ui, key)}
	if ui.prefs.last_account == account {
		delete(ui.prefs.last_account); ui.prefs.last_account = ""
		ui.settings_dirty = true
	}
	if key, _ := delete_key(&ui.prefs.default_retention, account); key != "" {
		delete(key)
		ui.settings_dirty = true
	}
	devices_wipe_prefs(ui, account)
	drafts_wipe(ui, prefix)
	speech_keys := make([dynamic]string, context.temp_allocator)
	for key in ui.prefs.tts_chats {
		if strings.has_prefix(key, prefix) {append(&speech_keys, key)}
	}
	for key in speech_keys {
		owned, _ := delete_key(&ui.prefs.tts_chats, key)
		delete(owned)
		ui.settings_dirty = true
	}
	modes := make([dynamic]string, context.temp_allocator)
	for key in ui.prefs.notify_modes {
		if strings.has_prefix(key, prefix) {append(&modes, key)}
	}
	for key in modes {
		owned, _ := delete_key(&ui.prefs.notify_modes, key)
		delete(owned)
	}
	if len(modes) != 0 {ui.settings_dirty = true}
	keys := make([dynamic]string, context.temp_allocator)
	for key in ui.reading_places {
		if strings.has_prefix(key, prefix) {append(&keys, key)}
	}
	for key in keys {
		owned, place := delete_key(&ui.reading_places, key)
		delete(place.message); delete(owned)
	}
}

@(private)
account_wipes_finish :: proc(ui: ^Ui_State) {
	for i := len(account_jobs) - 1; i >= 0; i -= 1 {
		job := account_jobs[i]
		if !account_wiping(job.kind) {continue}
		thread.join(job.worker)
		if job.departed {
			account_wipe_prefs(ui, job.account, fmt.tprintf("%s:", job.account))
			offline_wipe_persist(ui, job.account)
		}
		ordered_remove(&account_jobs, i)
		account_job_free(job, .Joined)
	}
}

@(private = "file")
account_exit_apply :: proc(ui: ^Ui_State, job: ^Account_Job) {
	if job.accounts_read && job.accounts_revision == ui.accounts_revision {
		accounts_adopt(ui, job.client, job.accounts, job.setup)
	} else {
		ui.devices.inventory_dirty = true
	}
	if job.departed {
		if ui.photo.account == job.account {photo_cancel(ui)}
		if item := job.signer; item != nil {
			for candidate, i in nip46_accounts {
				if candidate == item {ordered_remove(&nip46_accounts, i); break}
			}
			nip46_account_free(item)
		}
		local_signer_forget(job.account)
		account_departed(ui, job.client, job.account)
	}
	if !account_wiping(job.kind) {
		if job.error != "" {set_status(ui, strings.clone(job.error), .Error)}
		return
	}
	if job.departed {
		devices_wipe_applied(ui, job.account)
		prefix := fmt.tprintf("%s:", job.account)
		account_wipe_prefs(ui, job.account, prefix)
		staged_drafts_wipe(ui, prefix)
		offline_wipe(ui, job.account)
	}
	delete(ui.devices.wipe_report, reload_allocator())
	ui.devices.wipe_report, job.wipe_report = job.wipe_report, ""
	ui.devices.wipe_report_error = job.wipe_report_error
	auth_wipe_finished(ui, job.client, job.account, job.departed)
	if job.kind == .Wipe_Unlinked &&
	   !job.departed &&
	   ui.account_ref == "" &&
	   auth_job == nil &&
	   !accounts_have_tombstones(ui) {
		ui.accounts_open = len(ui.accounts) != 0
	}
}

@(private = "file")
conversation_deleted_persist :: proc(ui: ^Ui_State, job: ^Account_Job) {
	key := draft_key(job.account, job.group)
	message_unpin(ui, key)
	ui.settings_dirty |= draft_delete(ui, key)
	speech_key, _ := delete_key(&ui.prefs.tts_chats, key)
	ui.settings_dirty |= speech_key != ""
	delete(speech_key)
	mode_key, _ := delete_key(&ui.prefs.notify_modes, key)
	ui.settings_dirty |= mode_key != ""
	delete(mode_key)
	queue_changed := false
	for &p in ui.pending {
		if p.account_ref != job.account || p.group_id != job.group {continue}
		p.purged = true
		queue_changed = true
	}
	if queue_changed {save_offline(ui)}
	if ui.account_ref != job.account {return}
	if ui.prefs.last_chat == job.group {delete(ui.prefs.last_chat); ui.prefs.last_chat = ""}
	notes_key, _ := delete_key(&ui.prefs.notes_known, key)
	delete(notes_key)
	if ui.prefs.notes_group == job.group {delete(ui.prefs.notes_group); ui.prefs.notes_group = ""}
	owned, _ := delete_key(&ui.prefs.pinned, job.group)
	delete(owned)
	unread, _ := delete_key(&ui.prefs.unread_ids, job.group)
	delete(unread)
	folder_unplace(ui, job.group)
	ui.settings_dirty = true
}

@(private = "file")
conversation_deleted :: proc(ui: ^Ui_State, job: ^Account_Job) {
	current_account := ui.account_ref == job.account
	// live_apply can drop the row before the delete job returns, without clearing its composer.
	open :=
		current_account &&
		(ui.selected < 0 ? ui.prefs.last_chat == job.group : ui.chats[ui.selected].group_id == job.group)
	conversation_deleted_persist(ui, job)
	staged_files_free(staged_draft_take(ui, draft_key(job.account, job.group)))
	#reverse for p, i in ui.pending {
		if p.account_ref == job.account && p.group_id == job.group {discard_pending(ui, i)}
	}
	gs_forget_chat(ui, job.client, job.account, job.group)
	if ui.mi_account == job.account {
		#reverse for hit, i in ui.mi_hits {
			if hit.group != job.group {continue}
			mi_free_hit(hit)
			ordered_remove(&ui.mi_hits, i)
		}
	}
	if !current_account {return}
	if ui.messages_account == job.account && ui.messages_group == job.group {
		timeline_clear_content(ui)
		delete(ui.messages_group)
		ui.messages_group = ""
	}
	if ui.photo.account == job.account && ui.photo.group == job.group {photo_cancel(ui)}
	if open {
		voice_cancel()
		thread_clear(ui)
		staged_files_free(ui.staged)
		ui.staged = nil
		ed_set(ui, &ui.compose, "")
		ui.selected = -1
		close_group_info(ui)
	}
	for chat, i in ui.chats {
		if chat.group_id != job.group {continue}
		if ui.selected > i {ui.selected -= 1}
		append(&retired_chats, chat)
		ordered_remove(&ui.chats, i)
		refresh_filter_hits(job.client, ui)
		break
	}
	for chat, i in ui.archived {
		if chat.group_id != job.group {continue}
		append(&retired_chats, chat)
		ordered_remove(&ui.archived, i)
		break
	}
	clear(&ui.rail_rows)
}

@(private = "file")
apply_archive_job :: proc(ui: ^Ui_State, job: ^Account_Job, live: ^Live) {
	if ui.account_ref != job.account || account_revoked(ui, job.account) {return}
	if job.error != "" {
		set_status(ui, strings.clone(job.error), .Error)
		return
	}
	list := &job.chat_list
	list_ready := list.revision == chat_list_revision && list.err == "" && list.rows != nil
	open_target := ui.selected >= 0 && ui.chats[ui.selected].group_id == job.group
	if (job.kind == .Archive_Chat && open_target) ||
	   (job.kind == .Restore_Chat &&
			   (ui.page == .Archived || (job.open_chat && list_ready && ui.page == .Chats))) {
		park_conversation(ui)
	}
	if !list_ready {
		if live != nil {live.refresh_dirty = true}
	} else {
		chat_list_apply(ui, list)
		if job.open_chat && ui.page == .Chats {
			if !select_by_id(ui, job.client, job.group) {
				set_status(ui, tr("Couldn't open the restored chat. Please try again."), .Error)
				return
			}
			inbox_select_folder(ui, nil, "")
			clear(&ui.sidebar_filter)
			if ui.new_chat_open {close_new_chat(ui)}
		}
	}
	if job.kind == .Archive_Chat {
		toast(ui, tr("Chat archived."))
		ui.toast_until = rl.GetTime() + TOAST_ACTION_SECS
		ui.toast_archive = {
			account = strings.clone(job.account),
			group   = strings.clone(job.group),
			serial  = ui.toast_archive.serial + 1,
		}
	} else {
		set_status(ui, tr("Chat restored."), .Info)
	}
}

@(private)
account_accept_key_unconfirmed :: proc(ui: ^Ui_State, job: ^Account_Job) -> bool {
	if job.kind != .Accept || job.accept_status != .PEER_PQ_KEY_UNCONFIRMED {return false}
	if ui.account_ref != job.account {return true}
	if profile := device_current(ui); profile != nil {profile.dirty += {.Peer_Keys}}
	if ui.page == .Chats &&
	   ui.selected >= 0 &&
	   ui.chats[ui.selected].group_id == job.group &&
	   !modal_open(ui) {
		settings_open(ui, job.client, .Devices, anchor = "DevicePeerKeys")
	}
	set_status(
		ui,
		tr(
			"Invitation still pending. Open Settings → Account & devices → Linked devices to review contact keys, then try accepting again.",
		),
		.Error,
	)
	return true
}

@(private)
account_job_drain :: proc(ui: ^Ui_State, live: ^Live = nil) {
	jobs: for i := len(account_jobs) - 1; i >= 0; i -= 1 {
		job := account_jobs[i]
		if job.worker == nil {
			if account_revoked(ui, job.account) {
				ordered_remove(&account_jobs, i)
				account_job_free(job)
				continue
			}
			// The SDK forget operation must follow cancellation of this group's subscriptions.
			for timeline in timeline_retired {
				if string(timeline.account) == job.account &&
				   string(timeline.group) == job.group &&
				   !thread.is_done(timeline.worker) {
					continue jobs
				}
			}
			account_worker_start(job)
			continue
		}
		if !thread.is_done(job.worker) {continue}
		thread.join(job.worker)
		if archive_job_kind(job.kind) {
			ordered_remove(&account_jobs, i)
			apply_archive_job(ui, job, live)
			account_job_free(job, .Joined)
			continue
		}
		if account_exit(job.kind) {
			ordered_remove(&account_jobs, i)
			account_exit_apply(ui, job)
			account_job_free(job, .Joined)
			continue
		}
		if job.kind == .Enable_Disbanding || job.kind == .Disband || job.kind == .Acknowledge_Disband {
			ordered_remove(&account_jobs, i)
			disband_complete(ui, job)
			account_job_free(job, .Joined)
			continue
		}
		if job.kind == .Delete_Conversation {
			ordered_remove(&account_jobs, i)
			if job.error == "" {
				if ui.account_ref == job.account {
					chat_list_revision += 1
					search_revision += 1
					if live != nil {live.refresh_dirty = true}
				}
				conversation_deleted(ui, job)
			} else if !account_revoked(ui, job.account) {
				set_status(ui, strings.clone(job.error), .Error)
				if ui.account_ref == job.account &&
				   ui.selected >= 0 &&
				   ui.chats[ui.selected].group_id == job.group {
					load_members(job.client, ui)
					load_timeline(job.client, ui, string(ui.search_input[:]))
				}
			}
			account_job_free(job, .Joined)
			continue
		}
		if account_revoked(ui, job.account) ||
		   (job.kind == .Switch && !account_signed_in(ui, job.account)) {
			if job.kind == .Switch {devices_switch_failed(ui, job.account)}
			ordered_remove(&account_jobs, i)
			account_job_free(job, .Joined)
			continue
		}
		if account_accept_key_unconfirmed(ui, job) {
			ordered_remove(&account_jobs, i)
			account_job_free(job, .Joined)
			continue
		}
		if job.kind == .Switch && job.error != "" {devices_switch_failed(ui, job.account)}
		if job.undo_serial != 0 {undo_complete(ui, job.undo_serial, job.error != "")}
		form_active :=
			job.form != nil &&
			job.open_chat &&
			ui.page == .Chats &&
			!ui.add_account_open &&
			ui.new_chat_open &&
			ui.nc_page == job.form &&
			ui.account_ref == job.account
		if job.error != "" && job.undo_serial == 0 {
			// The sign-in card shows its own failure; the banner sits behind it.
			if job.kind == .Sign_In && (ui.account_ref == "" || ui.add_account_open) {
				ui.login_error = strings.clone(job.error)
			} else if job.form == nil || form_active {
				set_status(ui, strings.clone(job.error), .Error)
			}
		}
		if job.error != "" && form_active && job.result != "" {
			delete(ui.nc_created.id)
			ui.nc_created = {
				id              = job.result,
				skipped         = job.skipped,
				photo_requested = job.photo_requested,
			}
			job.result = ""
			ui.focus = .Compose
			if pane := nendo.scroll(nendo.id("NewChatPane")); pane.found {pane.position.y = 0}
		} else if job.error != "" &&
		   form_active &&
		   len(job.pic_data) > 0 &&
		   len(ui.nc_pic.data) == 0 {
			ext := strings.clone_to_cstring(
				fmt.tprintf(".%s", strings.trim_prefix(job.pic_media, "image/")),
				context.temp_allocator,
			)
			image := rl.LoadImageFromMemory(ext, raw_data(job.pic_data), i32(len(job.pic_data)))
			if image.data != nil {ui.nc_pic = Pic_Draft {
					data       = job.pic_data,
					media_type = job.pic_media,
					image      = image,
				}; job.pic_data = nil}
		}
		if job.error == "" {
			if job.kind == .Switch {
				finish_account_switch(ui, job.account, &job.chat_list)
				if ui.page == .Profile || ui.page == .Settings {load_profile(job.client, ui)}
			} else if job.kind == .Sign_In {
				finish_auth(ui, job.client, job.account, job.accounts, job.setup, &job.chat_list)
			} else if ui.account_ref == job.account {
				switch job.kind {
				case .Profile:
					reload_profile(ui, job.client)
					profile_edit_finish(ui)
					set_status(ui, tr("Profile text changes published."), .Info)
				case .Outbox, .Inbox:
					reload_profile(ui, job.client)
				case .Key_Package, .Read_Key_Packages, .Remove_Classical_Packages:
					kp_rows_free(&ui.kp_list); delete(ui.kp_list); ui.kp_list = job.key_rows
					job.key_rows = {}
					ui.kp_fetched = true
					delete(ui.kp_own_json)
					ui.kp_own_json = ""
					if job.kp_incomplete {
						set_status(
							ui,
							tr(
								"Couldn't verify every key package or confirm every deletion request. Please try again.",
							),
							.Error,
						)
					} else if job.kind == .Remove_Classical_Packages {
						set_status(
							ui,
							fmt.aprintf(
								tr(
									"Classical packages requested for deletion: %d. Quantum-safe packages kept: %d.",
								),
								job.kp_requested,
								job.kp_quantum,
							),
							.Info,
						)
					} else if job.kind == .Key_Package {
						set_status(
							ui,
							fmt.aprintf(
								tr("Key package published and found on %d relays."),
								job.accepted,
							),
							.Info,
						)
					}
				case .Relays:
					set_status(ui, tr("Relay lists republished."), .Info)
				case .Follow, .Unfollow:
					if job.kind == .Unfollow {
						contacts_load(ui, job.client)
						key, nick := delete_key(&ui.nicknames, job.target)
						delete(key); delete(nick)
						save_settings(ui)
						clear(&ui.sidebar_filter)
						reset_profile_view(ui)
						ui.selected_contact = -1
					} else {
						// The new row selects itself once the read lands.
						contacts_load(ui, job.client, job.target)
						clear(&ui.sidebar_filter)
						set_status(ui, tr("Contact added."), .Info)
					}
				case .Read_Contacts:
					nc_contacts_free(&ui.nc_contacts)
					ui.nc_contacts = job.contacts
					job.contacts = {}
					nc_add_chat_peers(ui, job.client, job.chat_list.members)
				case .Read_Archived:
					if !visible_archive_data(ui) {break}
					if job.chat_list.revision == chat_list_revision {
						chat_list_apply(ui, &job.chat_list)
					} else if live != nil {
						live.refresh_dirty = true
					}
				case .Open_Notes:
					ui.notes_open_pending = ui.page == .Chats
					if job.result != "" || job.chat_list.revision != chat_list_revision {
						chat_list_request(ui)
					} else {
						chat_list_revision += 1
						if live != nil {live.refresh_dirty = true}
						chat_list_apply(ui, &job.chat_list)
					}
				case .Create_Chat, .Open_DM, .Open_Chat:
					if job.open_chat && (job.form == nil || form_active) {
						if ui.new_chat_open {close_new_chat(ui)}
						ui.page, ui.focus = .Chats, .Compose
						gs_keep_open_chat(ui, job.result)
						if !select_by_id(ui, job.client, job.result) && job.opened_row != nil {
							// Discard snapshots started before this row was known.
							chat_list_revision += 1
							if live != nil {live.refresh_dirty = true}
							chat := row_to_ui(
								job.client,
								job.opened_row,
								job.account,
								job.chat_list.previews,
								job.chat_list.reading_previews,
								job.chat_list.members,
							)
							chat.search_only = chat.archived
							if chat.archived {append(&ui.archived, chat_clone(chat))}
							append(&ui.chats, chat)
							select_by_id(ui, job.client, job.result)
						}
					}
					notice: string
					if job.photo_requested &&
					   job.opened_row != nil &&
					   job.opened_row.presentation.avatar.tag != .Encrypted_Group_Image {
						notice = tr("Your group was created without the photo you chose.")
					}
					if job.skipped > 0 {
						skipped := fmt.tprintf(
							tr(
								job.skipped == 1 ? N_("%d person couldn't be added. Ask them to open White Noise, then invite them again.") : N_("%d people couldn't be added. Ask them to open White Noise, then invite them again."),
							),
							job.skipped,
						)
						notice = notice == "" ? skipped : fmt.tprintf("%s %s", notice, skipped)
					}
					if notice != "" {set_status(ui, strings.clone(notice), .Info)}
				case .Enable_Disbanding, .Disband, .Acknowledge_Disband:
				case .Leave, .Decline:
					timeline_cache_drop(job.account, job.group)
					if ui.photo.account == job.account &&
					   ui.photo.group == job.group {photo_cancel(ui)}
					if ui.selected >= 0 &&
					   ui.chats[ui.selected].group_id ==
						   job.group {ui.selected = -1; ui.show_members = false}
					if ui.location_open && ui.selected < 0 {geo_picker_close(ui)}
					chat_list_request(ui)
				case .Accept:
					chat_list_request(ui)
				case .Description:
					if ui.selected >= 0 &&
					   ui.chats[ui.selected].group_id ==
						   job.group {ui.desc_editing = false; load_members(job.client, ui)}
				case .Avatar:
					if local, ok := gpic_local[job.group];
					   ok {delete(local); delete_key(&gpic_local, job.group)}
					if ui.ov_open &&
					   ui.selected >= 0 &&
					   ui.chats[ui.selected].group_id == job.group {ov_close(ui)}
					chat_list_request(ui)
				case .Switch,
				     .Sign_In,
				     .Sign_Out,
				     .Remove,
				     .Wipe,
				     .Wipe_Unlinked,
				     .Archive_Chat,
				     .Restore_Chat,
				     .Undo_Archive,
				     .Delete_Conversation:
				}
			}
		}
		ordered_remove(&account_jobs, i); account_job_free(job, .Joined)
	}
}
// The signed-out account being restored, if any.
@(private)
account_signing_in :: proc() -> ^Account_Job {
	for job in account_jobs {if job.kind == .Sign_In {return job}}
	return nil
}

@(private)
account_resume_stage :: proc(job: ^Account_Job) -> int {
	return sync.atomic_load(&job.opening_chats) ? 1 : 0
}

@(private)
account_resume_label :: proc(stage: int) -> string {
	return stage == 1 ? tr("Opening your chats") : tr("Signing you in")
}
@(private)
account_pending_label :: proc(kind: Account_Operation) -> string {
	switch kind {
	case .Switch:
		return tr("Switching your account")
	case .Sign_In:
		return tr("Signing you in")
	case .Sign_Out:
		return tr("Signing out and removing your signer session")
	case .Remove, .Wipe_Unlinked:
		return tr("Removing your account from this device")
	case .Wipe:
		return tr("Signing out and wiping this device's copy of the profile")
	case .Profile:
		return tr("Publishing your profile")
	case .Outbox, .Inbox, .Relays:
		return tr("Publishing your relay lists")
	case .Key_Package:
		return tr("Publishing your key package")
	case .Read_Key_Packages:
		return tr("Loading your key packages")
	case .Remove_Classical_Packages:
		return tr("Checking key packages and requesting removal of classical ones")
	case .Follow, .Unfollow:
		return tr("Updating your contacts")
	case .Read_Contacts:
		return tr("Loading your contacts")
	case .Read_Archived:
		return tr("Loading your archived chats")
	case .Create_Chat:
		return tr("Creating your chat")
	case .Open_Notes:
		return tr("Opening your notes")
	case .Open_DM, .Open_Chat:
		return tr("Opening your chat")
	case .Accept:
		return tr("Accepting your invitation")
	case .Decline:
		return tr("Declining your invitation")
	case .Archive_Chat:
		return tr("Archiving your chat")
	case .Restore_Chat, .Undo_Archive:
		return tr("Restoring your chat")
	case .Leave:
		return tr("Leaving your group")
	case .Delete_Conversation:
		return tr("Deleting your conversation")
	case .Enable_Disbanding:
		return tr("Enabling group disbanding")
	case .Disband:
		return tr("Requesting group disbanding")
	case .Acknowledge_Disband:
		return tr("Dismissing the failed request")
	case .Description, .Avatar:
		return tr("Publishing your group profile")
	}
	return ""
}
@(private)
account_pending_ui :: proc(ui: ^Ui_State) {
	if owner := profile_pic_owner(); owner != "" {
		account_pending_row(
			nendo.id("ProfilePicturePending"),
			"ProfilePictureBusy",
			account_label(ui, owner),
			tr("Uploading and publishing your picture…"),
		)
	} else if ui.profile_pic_notice != "" {
		if nendo.box(nendo.id("ProfilePictureNotice"))(
		{
			width = nendo.grow(),
			padding = nendo.pad(8),
			gap = 10,
			align = {y = .Center},
			color = STATUS_BAR,
		},
		) {
			nendo.text(
				ui.profile_pic_notice,
				{
					font = FONT_BODY,
					size = 12,
					color = ui.profile_pic_notice_kind == .Error ? DANGER : TEXT,
				},
			)
			micro_button("ProfilePicDismiss", tr("Dismiss"))
		}
	}
	for job, i in account_jobs {
		if job.undo_serial != 0 && job.account == ui.account_ref {continue}
		account_pending_row(
			nendo.id("AccountPending", u32(i)),
			fmt.tprintf("AccountPendingBusy%d", i),
			account_label(ui, job.account),
			job.kind == .Sign_In ? account_resume_label(account_resume_stage(job)) : account_pending_label(job.kind),
		)
	}
	for item, i in nip46_accounts {
		if account_departing(item.account) || account_revoked(ui, item.account) {continue}
		if item.attach == nil && len(item.grants.grants) > 0 {
			if nendo.box(nendo.id("SignerPending", u32(i)))(
			{
				width = nendo.grow(),
				padding = nendo.pad(8),
				gap = 6,
				direction = .Column,
				color = STATUS_BAR,
			},
			) {
				nendo.text(
					fmt.tprintf(
						"%s · %s",
						account_label(ui, item.account),
						tr("Allow your signer's permissions to keep using this account."),
					),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
				nip46_grants_ui(item.grants)
				micro_button(fmt.tprintf("SignerAllow%d", i), tr("Allow and connect"))
			}
			continue
		}
		if item.state.state == "approval" ||
		   item.state.state == "connecting" ||
		   item.attach != nil {
			if nendo.box(nendo.id("SignerPending", u32(i)))(
			{
				width = nendo.grow(),
				padding = nendo.pad(8),
				gap = 10,
				align = {y = .Center},
				color = STATUS_BAR,
			},
			) {
				nendo.text(
					fmt.tprintf(
						"%s · %s",
						account_label(ui, item.account),
						nip46_label(item.state.state == "" ? "connecting" : item.state.state),
					),
					{font = FONT_BODY, size = 12, color = TEXT_DIM},
				)
				busy_bar(fmt.tprintf("SignerPendingBusy%d", i))
				if item.state.auth_url !=
				   "" {if nendo.box(nendo.id("SignerApproval", u32(i)))({padding = nendo.pad(5), color = ROW_BG}) {nendo.text(tr("Review signer approval link"), {font = FONT_BODY, size = 12, color = ACCENT})}}
			}
		}
	}
}

@(private = "file")
account_pending_row :: proc(id: nendo.Id, busy_id, owner, action: string) {
	if nendo.box(id)(
	{
		width = nendo.grow(),
		padding = nendo.pad(8),
		gap = 10,
		align = {y = .Center},
		color = STATUS_BAR,
	},
	) {
		nendo.text(
			fmt.tprintf("%s · %s", owner, action),
			{font = FONT_BODY, size = 12, color = TEXT_DIM},
		)
		busy_bar(busy_id)
	}
}
@(private)
account_relays_start :: proc(
	ui: ^Ui_State,
	client: ^marmot.Client,
	relays: []cstring,
	kind: Account_Operation,
) {
	job := account_job_new(ui, client, kind); if job == nil {return}
	job.relays = make([]cstring, len(relays))
	for relay, i in relays {job.relays[i] = strings.clone_to_cstring(string(relay))}
	account_job_start(job)
}

@(private)
account_departing :: proc(account: string) -> bool {
	for job in account_jobs {
		if job.account == account && account_exit(job.kind) {return true}
	}
	return false
}
