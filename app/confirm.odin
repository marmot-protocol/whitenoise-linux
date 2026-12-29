// One confirm modal for every destructive action: ask before deleting,
// leaving, blocking, removing a member, changing admin rights,
// declining an invite, dropping a relay, or changing a group's
// disappearing-message timer.
//
// Call sites hand over the intent (kind + subject) instead of acting;
// run_confirm performs it once the user says yes. The two-step "arm the
// button" pattern in the Keys / Storage / Advanced pages predates this
// and stays as it is: those rows have no subject to name.
package main

import "core:fmt"
import "core:slice"
import "core:strings"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

Confirm_Kind :: enum {
	None,
	Delete_All, // delete for everyone
	Delete_Me, // hide locally
	Enable_Disbanding,
	Disband,
	Say_GM,
	Leave_Group,
	Leave_Chat,
	Delete_Group,
	Delete_Local_Copy,
	Block,
	Remove_Contact,
	Delete_Theme,
	Discard_Theme_Edit,
	Discard_Profile,
	Delete_Folder,
	Remove_Member,
	Promote,
	Demote,
	Step_Down,
	Decline_Invite,
	Remove_Relay,
	Remove_Inbox,
	Sign_Out,
	Retention, // disappearing-message timer; seconds ride Confirm.idx
	Reset_Devices,
	Wipe_Account,
	Wipe_Unlinked,
	Remove_Linked_Device,
	Reject_Sign_In,
	Device_Start_Fresh,
	Enable_Account_Devices,
	Activation_Undelivered,
}

Confirm :: struct {
	kind:    Confirm_Kind,
	arg:     string, // message id, member hex, relay url: whatever the kind acts on
	name:    string, // what the copy names ("Ana", "wss://relay.example")
	idx:     int, // relay index, retention seconds, or other-admin count
	account: string, // owning account for account-scoped actions
	group:   string,
}

// Title, body, and the danger button's label per kind.
confirm_copy :: proc(c: Confirm, ui: ^Ui_State = nil) -> (title, body, action: string) {
	switch c.kind {
	case .None:
		return "", "", ""
	case .Delete_All:
		return N_(
			"Delete this message?",
		), N_("It disappears for everyone in the chat. Once deleted, it can't be restored."), N_("Delete for everyone")
	case .Delete_Me:
		return N_(
			"Delete this message for you?",
		), N_("It stays for everyone else. You won't see it on this device again."), N_("Delete for me")
	case .Say_GM:
		return N_("Send GM?"), N_("Send your daily GM to this chat?"), N_("Send")
	case .Leave_Group:
		return N_(
			"Leave this group?",
		), N_("You stop receiving its messages. Rejoining needs a new invite."), N_("Leave")
	case .Leave_Chat:
		return N_(
			"Leave this chat?",
		), N_("You stop receiving its messages. Rejoining needs a new invite."), N_("Leave")
	case .Delete_Group:
		return N_(
			"Delete this group?",
		), N_("The conversation and its messages are removed from this device. This can't be undone."), N_("Delete")
	case .Delete_Local_Copy:
		return N_(
			"Delete from this device?",
		), N_("This permanently deletes the chat history, draft and queued messages on this device. You won't leave the chat. New messages can bring it back."), N_("Delete from this device")
	case .Block:
		return N_(
			"Block this contact?",
		), N_("Their messages stay hidden until you show them. Nothing is published, and you can unblock them here."), N_("Block")
	case .Delete_Theme:
		return N_(
			"Delete this theme?",
		), N_("Its file is removed from this device. Themes shared into a chat stay there."), N_("Delete")
	case .Discard_Theme_Edit:
		return N_(
			"Discard your theme changes?",
		), N_("The colors and settings you changed in the editor are lost."), N_("Discard")
	case .Discard_Profile:
		return N_(
			"Discard your text draft?",
		), N_("Discarding your text draft won't undo a picture upload or publication."), N_("Discard")
	case .Delete_Folder:
		return N_(
			"Delete this folder?",
		), N_("Only the folder is removed. Its chats stay in your chat list."), N_("Delete")
	case .Remove_Contact:
		return N_(
			"Remove this contact?",
		), N_("They come off your published contact list. Groups you already share stay as they are."), N_("Remove")
	case .Remove_Member:
		return N_(
			"Remove this member?",
		), N_("They lose access to new messages in this group."), N_("Remove")
	case .Promote:
		return N_(
			"Make this member an admin?",
		), N_("Admins can add and remove members and change group details."), N_("Promote")
	case .Demote:
		return N_(
			"Remove admin rights?",
		), N_("They stay in the group as a regular member."), N_("Demote")
	case .Step_Down:
		if c.idx == 0 {
			return N_(
				"Step down as admin?",
			), N_("You're the only admin. If you step down, you stay a member but the group will have no admins."), N_("Step down")
		}
		return N_(
			"Step down as admin?",
		), N_("You stay in the group, but another admin has to grant the rights back."), N_("Step down")
	case .Decline_Invite:
		return N_(
			"Decline this invitation?",
		), N_("The chat leaves your list. Joining later needs a new invite."), N_("Decline")
	case .Remove_Relay, .Remove_Inbox:
		return N_(
			"Remove this relay?",
		), N_("The updated list is published to your relays."), N_("Remove")
	case .Sign_Out:
		// idx 1: a remote-signer account, which this device can't sign back in.
		if c.idx == 1 {
			return N_(
				"Sign out of this account?",
			), N_("Your private contact notes and photos are deleted. Your chats stay. To sign back in, connect your remote signer again."), N_("Sign out")
		}
		return N_(
			"Sign out of this account?",
		), N_("Your private contact notes and photos are deleted. Your key and chats stay. You can sign back in without your secret key."), N_("Sign out")
	case .Wipe_Account:
		if c.idx == 1 {
			return N_(
				"Remove account from this device?",
			), N_("Your keys and chats are deleted from this device. This device may leave chats or hand them off to linked devices. Other linked devices keep their chats. Cleanup can take a minute or more. This can't be undone."), N_("Remove from this device")
		}
		return N_(
			"Remove account from this device?",
		), N_("This device tries to leave its chats, then deletes its local copy of the profile, including its keys and chats. This can't be undone."), N_("Remove from this device")
	case .Enable_Disbanding:
		return N_("Enable disbanding?"),
			N_("Admins will be able to end this group for everyone. Enabling this doesn't end the group."),
			N_("Enable disbanding")
	case .Disband:
		return N_("Disband this group for everyone?"),
			N_("Nobody will be able to send new messages. This can't be undone. Your chat history stays on this device."),
			N_("Disband for everyone")
	case .Wipe_Unlinked:
		return N_(
			"Remove this unlinked profile?",
		), N_("This deletes the keys and chats for this profile from this device. It doesn't remove the profile or its chats from other devices. This can't be undone."), N_("Remove from this device")
	case .Reset_Devices:
		return N_(
			"Reset this device list?",
		), N_("This device forgets its local device list and unfinished sync. Your chats and keys stay. Link again to get a new device list."), N_("Reset and link again")
	case .Remove_Linked_Device:
		return N_(
			"Remove this device?",
		), N_("It will stop receiving this profile's messages. A chat admin may need to remove it from chats that don't support linked devices."), N_("Remove device")
	case .Reject_Sign_In:
		return N_(
			"Mark this sign-in as not you?",
		), N_("Your other linked devices will refuse this sign-in's link request and warn you about it. Someone may have your private key."), N_("This wasn't me")
	case .Device_Start_Fresh:
		return N_(
			"Start fresh on this device?",
		), N_("Earlier sign-ins stop prompting you. Until you link, only future invitations will appear here."), N_("Start fresh")
	case .Enable_Account_Devices:
		return N_(
			"Turn on linked devices?",
		), N_("Other members' linked devices can join without an admin. This can't be turned off."), N_("Turn on linked devices")
	case .Activation_Undelivered:
		return N_(
			"Some chat changes weren't delivered",
		), N_("Affected members may miss the change. Turning on linked devices now dismisses the relay refusals for those earlier changes."), N_("Turn on anyway")
	case .Retention:
		body = N_("Messages already in the chat are affected, not only new ones. Everyone in the group sees the change.")
		if ui != nil && c.arg != "" && c.arg == ui.notes_primary {
			body = N_("This changes the timer for your existing and new notes. Your notes stay private.")
			if len(ui.notes_groups) > 1 {
				body = N_("This changes the timer for existing and new notes in your shared notes group. Earlier copies keep their own timers.")
			}
		}
		return N_("Change disappearing messages?"), body, N_("Change timer")
	}
	return "", "", ""
}

// One clipped line of a message, cut between runes: the confirm's
// subject card, the reply banner and the thread breadcrumb. Attachment-
// only rows have no body and get no subject card.
msg_preview :: proc(msg: Msg_Ui) -> string {
	line := msg.body
	if msg.unsupported {
		line = msg.event_summary.title != "" ? msg.event_summary.title : tr("Unsupported event")
	}
	if nl := strings.index_byte(line, '\n'); nl >= 0 {
		line = line[:nl]
	}
	if len(line) > 70 {
		return fmt.tprintf("%s…", line[:rune_snap(line, 70)])
	}
	return line
}

@(private)
account_ask_sign_out :: proc(ui: ^Ui_State, wipe: bool = false) {
	account := ui.account_ref
	name := account_label(ui, account)
	if !wipe {
		confirm_ask(ui, .Sign_Out, account, name, account_local(ui) ? 0 : 1)
		return
	}
	profile := device_current(ui)
	linked :=
		profile == nil ||
		.Roster not_in profile.known ||
		(profile.view.roster != nil && profile.view.roster.len != 0)
	confirm_ask(ui, .Wipe_Account, account, name, int(linked))
}

confirm_ask :: proc(
	ui: ^Ui_State,
	kind: Confirm_Kind,
	arg: string,
	name: string = "",
	idx: int = -1,
	source_group: string = "",
) {
	if kind == .Wipe_Unlinked && !account_revoked(ui, arg) {return}
	// Frees the previous ask's payload, which confirm_close left alone.
	delete(ui.confirm.arg)
	delete(ui.confirm.name)
	delete(ui.confirm.group)
	delete(ui.confirm.account)
	ui.confirm = Confirm {
		kind = kind,
		arg  = strings.clone(arg),
		name = strings.clone(name),
		idx  = idx,
	}
	#partial switch kind {
	case .Delete_All, .Delete_Me:
		ui.confirm.account = strings.clone(ui.account_ref)
		ui.confirm.group = strings.clone(message_group(ui, source_group))
	case .Leave_Group, .Leave_Chat, .Enable_Disbanding, .Disband:
		ui.confirm.account = strings.clone(ui.account_ref)
		ui.confirm.group = strings.clone(arg)
	case .Remove_Member:
		ui.confirm.account = strings.clone(ui.account_ref)
		ui.confirm.group = strings.clone(message_group(ui))
	case .Delete_Group,
	     .Remove_Relay,
	     .Remove_Inbox,
	     .Delete_Local_Copy,
	     .Reset_Devices,
	     .Remove_Linked_Device,
	     .Reject_Sign_In,
	     .Device_Start_Fresh,
	     .Enable_Account_Devices,
	     .Activation_Undelivered:
		ui.confirm.account = strings.clone(ui.account_ref)
	}
	if kind == .Step_Down {
		ui.confirm.idx = 0
		for member in ui.members {
			if member.is_admin && !member.is_self {
				ui.confirm.idx += 1
			}
		}
	}
	confirm_shown = kind
}

// The kind the modal renders while it animates out, after the live
// state says .None.
confirm_shown: Confirm_Kind

confirm_close :: proc(ui: ^Ui_State) {
	// Only the kind is cleared: the modal is still on screen leaving,
	// so its subject text has to outlive the close. The next ask frees
	// it.
	ui.confirm.kind = .None
	delete(ui.confirm.group)
	ui.confirm.group = ""
}

confirm_modal :: proc(ui: ^Ui_State) {
	shown := ui.confirm
	if shown.kind == .None {
		shown.kind = confirm_shown
	}
	title, body, action := confirm_copy(shown, ui)
	if nendo.box(nendo.id("ConfirmModal"))(
	{
		width = nendo.fixed(modal_w(nendo.id("ConfirmModal"), 400)),
		height = nendo.fit(max = modal_h(1200)),
		direction = .Column,
		padding = nendo.pad(20),
		gap = 10,
		color = CARD,
		radius = rr(16),
		border = {color = CARD_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			z = 16,
			offset = {0, rise(nendo.id("ConfirmModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
	},
	) {
		confirm_body(ui, shown, title, body)
		if nendo.box(nendo.id("ConfirmActions"))(
		{width = nendo.grow(), gap = 10, padding = {top = 6}},
		) {
			if nendo.box(nendo.id("ConfirmCancel"))(
			{
				width = single_pane() ? nendo.grow() : nendo.fit(),
				height = nendo.fit(min = tap_size() ? tap_min() : 0),
				padding = {left = 16, right = 16, top = 9, bottom = 9},
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(9),
				border = {color = FIELD_BORDER, width = bw()},
			},
			) {
				nendo.text(
					shown.kind == .Activation_Undelivered ? tr("Wait") : tr("Cancel"),
					{font = FONT_TITLE, size = 13, color = TEXT},
				)
			}
			if !single_pane() {if nendo.box(nendo.id("ConfirmGap"))({width = nendo.grow()}) {}}
			if nendo.box(nendo.id("ConfirmGo"))(
			{
				width = single_pane() ? nendo.grow() : nendo.fit(),
				height = nendo.fit(min = tap_size() ? tap_min() : 0),
				padding = {left = 16, right = 16, top = 9, bottom = 9},
				align = {x = .Center, y = .Center},
				color = shown.kind == .Say_GM ? ACCENT : (hovered() ? DANGER : ROW_BG),
				radius = rr(9),
				border = {color = shown.kind == .Say_GM ? ACCENT : DANGER, width = bw()},
			},
			) {
				nendo.text(
					tr(action),
					{
						font = FONT_TITLE,
						size = 13,
						color = shown.kind == .Say_GM ? ON_ACCENT : (hovered() ? BG : DANGER),
					},
				)
			}
		}
	}
}

@(private)
confirm_body :: proc(ui: ^Ui_State, shown: Confirm, title, body: string) {
	if nendo.box(nendo.id("ConfirmBody"))(
	{
		width = nendo.grow(),
		height = nendo.fit(),
		direction = .Column,
		gap = 10,
		clip = {y = true, scroll = true},
	},
	) {
		nendo.text(tr(title), {font = FONT_TITLE, size = 18, color = TEXT})
		scrollbar(nendo.id("ConfirmBody"), 17)
		account_subject := shown.kind == .Wipe_Account || shown.kind == .Wipe_Unlinked
		if len(ui.confirm.name) > 0 && account_subject {
			if nendo.box(nendo.id("ConfirmAccount"))(
			{width = nendo.grow(), gap = 10, align = {y = .Center}},
			) {
				avatar("ConfirmAvatar", 0, ui.confirm.arg, ui.confirm.name, 36)
				nendo.text(ui.confirm.name, {font = FONT_TITLE, size = 16, color = TEXT})
			}
		} else if len(ui.confirm.name) > 0 {
			if nendo.box(nendo.id("ConfirmSubject"))(
			{
				width = nendo.grow(),
				direction = .Column,
				padding = nendo.pad(10),
				color = ROW_BG,
				radius = rr(8),
				border = {color = FIELD_BORDER, width = bw()},
			},
			) {
				if single_pane() &&
				   shown.kind != .Block &&
				   shown.kind != .Remove_Contact &&
				   shown.kind != .Delete_All &&
				   shown.kind != .Delete_Me &&
				   shown.kind != .Say_GM {
					mono_lines(ui.confirm.name, modal_w(nendo.id("ConfirmModal"), 400) - 60, TEXT)
				} else {
					nendo.text(ui.confirm.name, {font = FONT_BODY, size = 13, color = TEXT})
				}
			}
		}
		nendo.text(tr(body), {font = FONT_BODY, size = 12, color = TEXT_DIM})
		if shown.kind == .Wipe_Account {
			note := nendo.Text_Style {
				font  = FONT_BODY,
				size  = 12,
				color = TEXT_DIM,
			}
			if account_local(ui, shown.arg) {
				nendo.text(tr("To sign back in, you need a saved copy of your secret key."), note)
			} else {
				nendo.text(tr("Your private key stays with your signer."), note)
			}
			nendo.text(
				shown.idx == 0 ? tr("Signing back in or restoring settings won't restore deleted chats.") : tr("Linking again can bring back some chat history from another device."),
				note,
			)
		}
		if shown.kind in UNDO_KINDS {
			nendo.text(
				tr("You'll have a few seconds to undo this."),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
		}
	}
}

// Input while the modal is open; Enter confirms, Escape and the
// backdrop cancel.
handle_confirm :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if rl.IsKeyPressed(.ESCAPE) {
		activation_wait(ui)
		confirm_close(ui)
		return
	}
	go := rl.IsKeyPressed(.ENTER) || clicked("ConfirmGo")
	if go {
		run_confirm(ui, client)
		return
	}
	if mouse_released() &&
	   (clicked("ConfirmCancel") || !nendo.pointer_over(nendo.id("ConfirmModal"))) {
		activation_wait(ui)
		confirm_close(ui)
	}
}

run_confirm :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	c := ui.confirm
	// The action reads c, so the state clears after the switch.
	defer confirm_close(ui)

	switch c.kind {
	case .None:
	case .Say_GM:
		if ui.selected >= 0 &&
		   ui.chats[ui.selected].group_id == c.arg &&
		   !ui.chats[ui.selected].archived {
			gm_send(ui, client)
		}
	case .Delete_All:
		if c.account == ui.account_ref && timeline_group_matches(ui, c.group) {undo_queue(ui, c)}
	case .Delete_Me:
		if c.account != ui.account_ref || !timeline_group_matches(ui, c.group) {return}
		message_hide(ui, c.group, c.arg)
		save_hidden(ui)
		load_timeline(client, ui)
	case .Delete_Local_Copy:
		if c.account != ui.account_ref {return}
		for rows in ([2][]Chat_Row_Ui{ui.chats[:], ui.archived[:]}) {
			for chat in rows {
				if chat.group_id != c.arg || chat.search_only {continue}
				if !can_delete_local_copy(ui, chat) {return}
				job := account_job_new(ui, client, .Delete_Conversation)
				if job == nil {return}
				delete(job.group)
				job.group = strings.clone(c.arg)
				job.local_history_only = true
				account_job_start(job)
				return
			}
		}
	case .Leave_Group, .Leave_Chat, .Delete_Group:
		if c.account != ui.account_ref ||
		   conversation_exit_kind(ui) != c.kind ||
		   ui.chats[ui.selected].group_id != c.arg {return}
		if c.kind == .Delete_Group {
			account_job_start(account_job_new(ui, client, .Delete_Conversation))
		} else {
			undo_queue(ui, c)
		}
	case .Block:
		ui.blocked[strings.clone(c.arg)] = true
		save_settings(ui)
		chat_list_request(ui) // re-phrase rail previews without them
	case .Delete_Theme:
		delete_theme(ui, c.idx)
	case .Discard_Theme_Edit:
		theme_edit_close(ui, .Discard)
	case .Discard_Profile:
		ui.focus = .Compose
		profile_edit_finish(ui)
	case .Delete_Folder:
		// Folder names are unique; resolve again instead of trusting a stale index.
		for name, i in ui.prefs.folders {
			if name == c.arg {
				delete_folder(ui, i)
				break
			}
		}
	case .Remove_Contact:
		remove_contact(ui, client, c.arg)
	case .Remove_Member:
		if c.account != ui.account_ref ||
		   c.group == "" ||
		   c.group != message_group(ui) ||
		   selected_chat_is_dm(ui) ||
		   !self_is_admin(ui) {return}
		for member in ui.members {
			if member.id_hex == c.arg && !member.is_self {undo_queue(ui, c); break}
		}
	case .Promote:
		admin_op(ui, client, "promote", c.arg)
	case .Demote, .Step_Down:
		admin_op(ui, client, "demote", c.arg)
	case .Decline_Invite:
		decline_invite(ui, client)
	case .Remove_Relay, .Remove_Inbox:
		if c.account != ui.account_ref {return}
		if ui.profile_pending {
			set_status(ui, tr("Wait for your relay lists to load and try again."), .Info)
			return
		}
		relays := c.kind == .Remove_Relay ? ui.profile.nip65[:] : ui.profile.inbox[:]
		if !slice.contains(relays, c.arg) {return}
		updated := relays_without(relays, c.arg)
		if c.kind ==
		   .Remove_Relay {set_relays(ui, client, updated)} else {set_inbox_relays(ui, client, updated)}
	case .Sign_Out:
		account_job_start(account_job_new(ui, client, .Sign_Out, c.arg))
	case .Wipe_Account:
		if c.arg == ui.account_ref && account_signed_in(ui, c.arg) && !account_revoked(ui, c.arg) {
			account_job_start(account_job_new(ui, client, .Wipe, c.arg))
		}
	case .Enable_Disbanding, .Disband:
		if !disband_confirmed(ui, c) {return}
		kind := c.kind == .Disband ? Account_Operation.Disband : Account_Operation.Enable_Disbanding
		account_job_start(account_job_new(ui, client, kind))
	case .Wipe_Unlinked:
		if account_revoked(ui, c.arg) {
			account_job_start(account_job_new(ui, client, .Wipe_Unlinked, c.arg))
		}
	case .Reset_Devices:
		if c.account == ui.account_ref {
			if profile := device_current(ui);
			   profile != nil && device_command_current(profile, {kind = .Reset}) {
				device_queue(ui, {kind = .Reset})
			}
		}
	case .Remove_Linked_Device:
		command := Device_Command {
			kind = .Remove_Sibling,
			slot = c.arg,
		}
		if c.account == ui.account_ref {
			if profile := device_current(ui);
			   profile != nil && device_command_current(profile, command) {
				device_queue(ui, command)
			}
		}
	case .Reject_Sign_In, .Device_Start_Fresh:
		if c.account != ui.account_ref {return}
		command := Device_Command {
			kind     = c.kind == .Reject_Sign_In ? .Answer_Sign_In : .Start_Fresh,
			slot     = c.arg,
			response = .REJECT,
		}
		if profile := device_current(ui);
		   profile != nil && device_command_current(profile, command) {device_queue(ui, command)}
	case .Enable_Account_Devices, .Activation_Undelivered:
		activation_confirm(ui, client, c)
	case .Retention:
		// idx is the captured duration. The open chat must still be the
		// group named in arg; a later selection is not a substitute.
		secs: u64
		known := false
		if c.idx >= 0 {
			secs = u64(c.idx)
			for preset in RETENTION_SECS {
				if preset == secs {
					known = true
					break
				}
			}
		}
		open := ui.selected >= 0 && ui.selected < len(ui.chats)
		if known &&
		   open &&
		   len(c.arg) > 0 &&
		   ui.chats[ui.selected].group_id == c.arg &&
		   !selected_chat_is_dm(ui) &&
		   self_is_admin(ui, require_current = true) {
			ui.group_retention = secs
			spawn_op(ui, client, .Retention, "", "", secs)
		} else {
			set_status(
				ui,
				strings.clone(tr("Couldn't change disappearing messages. Please try again.")),
				.Error,
			)
		}
	}
}

// The relay list minus one entry, as the cstrings the setters take.
relays_without :: proc(relays: []string, skip: string) -> []cstring {
	out := make([dynamic]cstring, context.temp_allocator)
	for relay in relays {
		if relay != skip {
			append(&out, strings.clone_to_cstring(relay, context.temp_allocator))
		}
	}
	return out[:]
}

decline_invite :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.selected < 0 {
		return
	}
	account_job_start(account_job_new(ui, client, .Decline))
}
