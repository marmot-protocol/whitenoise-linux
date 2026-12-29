package main

import "core:strings"

import marmot "../marmot"

// A single Notes timeline can combine several source groups. Never store
// a copy of the body: the current projection owns edits and visibility.
Message_Pin :: struct {
	group, id: string,
}

@(private)
pin_chat_key :: proc(ui: ^Ui_State) -> string {
	chat := message_group(ui)
	if chat == "" || chat_holds_media(ui.chats[ui.selected]) {return ""}
	return draft_key(ui.account_ref, chat)
}

@(private)
message_pin_key :: proc(ui: ^Ui_State, msg: Msg_Ui) -> string {
	if !message_menu_allowed(ui, msg) || msg.deleted || msg_blocked(ui, msg) ||
	   message_hidden(ui.hidden, msg.group, msg.id) || !timeline_group_matches(ui, msg.group) {
		return ""
	}
	return pin_chat_key(ui)
}

@(private)
message_unpin :: proc(ui: ^Ui_State, key: string) {
	if key not_in ui.prefs.message_pins {return}
	owned, pin := delete_key(&ui.prefs.message_pins, key)
	if ui.exhausted_pin == pin {ui.exhausted_pin = {}}
	delete(owned); delete(pin.group); delete(pin.id)
	ui.settings_dirty = true
}

@(private)
message_pin_toggle :: proc(ui: ^Ui_State, msg: Msg_Ui) {
	key := message_pin_key(ui, msg)
	if key == "" {return}
	remove := ui.prefs.message_pins[key] == Message_Pin{msg.group, msg.id}
	message_unpin(ui, key)
	if !remove {
		ui.prefs.message_pins[strings.clone(key)] = {strings.clone(msg.group), strings.clone(msg.id)}
		ui.settings_dirty = true
	}
	if ui.search_open {toast(ui, remove ? tr("Message unpinned") : tr("Message pinned"))}
}

@(private)
message_pin_preview :: proc(ui: ^Ui_State, pin: Message_Pin) -> (label: string, available: bool) {
	if !timeline_group_matches(ui, pin.group) || message_hidden(ui.hidden, pin.group, pin.id) {
		return tr("Message unavailable"), false
	}
	if ui.messages_account == ui.account_ref && ui.messages_group == message_group(ui) {
		for &msg in ui.messages {
			if msg.id != pin.id || msg.group != pin.group {continue}
			if msg.deleted || msg_blocked(ui, msg) {return tr("Message unavailable"), false}
			preview := msg_preview(msg)
			return preview != "" ? preview : tr("Pinned message"), true
		}
	}
	if ui.gs_jump_pending && ui.jump_id == pin.id && ui.jump_group == pin.group {
		return tr("Looking for pinned message…"), false
	}
	if ui.exhausted_pin == pin {return tr("Message unavailable"), false}
	if ui.timeline_loading || ui.tl_has_more || ui.tl_has_after {
		return tr("Go to pinned message"), true
	}
	return tr("Message unavailable"), false
}

@(private)
handle_message_pin :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if ui.search_open || (!clicked("PinJump") && !clicked("PinRemove")) {return false}
	key := pin_chat_key(ui)
	pin := ui.prefs.message_pins[key]
	if pin.id == "" {return false}
	if clicked("PinRemove") {
		if ui.gs_jump_pending && ui.jump_id == pin.id && ui.jump_group == pin.group {
			ui.gs_jump_pending = false
			jump_clear(ui)
		}
		message_unpin(ui, key)
		return true
	}
	if _, available := message_pin_preview(ui, pin); !available {return true}
	jump_set(ui, pin.id, pin.group)
	ui.reading_pending = {}
	ui.gs_jump_pending, ui.scroll_pending = true, false
	// The search seeker pages backwards. Start from latest if a newer
	// page might contain the target.
	if ui.tl_has_after && !timeline_has_jump(ui) {timeline_start(client, ui, "")}
	return true
}
