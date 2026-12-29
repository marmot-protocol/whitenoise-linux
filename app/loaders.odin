package main

import "core:encoding/json"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:thread"
import "core:time"
import "core:unicode"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

// Subscription opening window and each cursor-based pagination step.
TL_PAGE :: 100

load_timeline :: proc(client: ^marmot.Client, ui: ^Ui_State, search: string = "") {
	if client == nil || ui.selected < 0 {
		return
	}
	if !timeline_scope(ui, search) || thread.is_done(timeline_job.worker) {
		timeline_start(client, ui, search)
		return
	}
	// Local hides, completed sends, media retries, and profile changes only
	// need to re-project the retained snapshot. Wire changes arrive via next.
	if timeline_page != nil {
		timeline_apply(
			client,
			ui,
			timeline_page,
			cached = ui.timeline_loading,
			preserve_scroll = true,
		)
	}
}

@(private = "file")
message_origin_view :: proc(record: ^marmot.Timeline_Message_Record) -> Message_Origin {
	legacy := record.imported_from
	if typed := record.history_import_provenance; typed != nil {
		switch typed.tag {
		case .BACKUP:
			return {kind = .Backup}
		case .DEVICE:
			slot := string(typed.body.device.device_slot_id_hex)
			label := ""
			if slot != "" && legacy != nil && string(legacy.device_slot_id_hex) == slot {
				label = string(legacy.device_label)
			}
			return {kind = .Device, slot = slot, label = label}
		}
	} else if legacy != nil {
		return {
			kind = .Device,
			slot = string(legacy.device_slot_id_hex),
			label = string(legacy.device_label),
		}
	}
	return {}
}

@(private)
timeline_apply :: proc(
	client: ^marmot.Client,
	ui: ^Ui_State,
	page: ^marmot.Timeline_Page,
	cached := false,
	preserve_scroll := false,
	live_at: time.Tick = {},
) {
	timing_start := time.tick_now()
	defer local_timing_end(.timeline_apply, timing_start)
	account := strings.clone_to_cstring(ui.account_ref, context.temp_allocator)
	ui.tl_has_more = page.has_more_before
	ui.tl_has_after = page.has_more_after
	// A window without the tail misses live arrivals. Never restore a stale count.
	if ui.tl_has_after {clear_jump_unread(ui)}

	// Message textures are owned by the media_textures session cache
	// now (shared across reloads), so rows never free them.

	// Row indices and block ids move with the reload, so a live update
	// invalidates a selection: drop it unless a drag is in progress.
	if !sel_dragging {
		sel_clear(ui)
	}

	// Ids present before this reload. marmot stores an outgoing message
	// locally before the relay ack, so its record shows up while the
	// send worker is still in flight; the build loop below hides that
	// copy so the grayed pending row stays alone until the ack.
	chat := &ui.chats[ui.selected]
	group_id := chat.group_id
	hold_media := chat_holds_media(chat^)
	profile_client := hold_media ? nil : client
	inflight := make(map[[2]string]int, context.temp_allocator)
	for p in ui.pending {
		if !p.failed && len(p.atts) == 0 && pending_in_timeline(ui, p) {
			inflight[{p.group_id, p.body}] += 1
		}
	}
	// Thread replies fold into their parent rows after the page is built.
	thread_counts := make(map[[2]string]int, context.temp_allocator)

	previous := make([]Msg_Ui, len(ui.messages), context.temp_allocator)
	copy(previous, ui.messages[:])
	previous_ids := make(map[[2]string]int, context.temp_allocator)
	if ui.messages_group == group_id &&
	   ui.messages_account == ui.account_ref &&
	   ui.messages_hold_media == hold_media {
		for msg, i in previous {
			key := [2]string{msg.group, msg.id}
			previous_ids[key] = i
		}
	} else {
		// Revealed blocked runs collapse again when you leave the chat.
		for id in ui.blocked_open {delete(id)}
		clear(&ui.blocked_open)
	}
	delete(ui.messages_group)
	delete(ui.messages_account)
	ui.messages_group = strings.clone(group_id)
	ui.messages_account = strings.clone(ui.account_ref)
	ui.messages_hold_media = hold_media
	defer append(&retired_messages, ..previous)
	clear(&ui.messages)
	for i in 0 ..< page.messages_len {
		record := &page.messages[i]
		origin_group := record.group_id_hex != nil ? string(record.group_id_hex) : group_id
		plaintext := string(record.plaintext)
		class := timeline_record_class(record, plaintext)
		if class == .Modifier || class == .Hidden {
			continue
		}

		id_str := record.message_id_hex != nil ? string(record.message_id_hex) : ""
		key := [2]string{origin_group, id_str}
		sender := record.sender != nil ? string(record.sender) : "?"
		sent := string(record.direction) == "sent"
		mine := sent || message_is_mine(nil, record.sender, ui.account_ref)
		delivery := marmot.Delivery_State.NOT_APPLICABLE
		delivery_detail: Delivery_Detail
		if sent {
			delivery = .PENDING
			if record.invalidation_status != nil &&
			   string(record.invalidation_status) == "local_publish_failed" {
				delivery = .FAILED
			} else if record.source_message_id_hex != nil || record.recipient_confirmed {
				delivery = .DELIVERED
			}
			if record.recipient_confirmed {
				delivery_detail = .Recipient_Confirmed
			} else if record.invalidation_status != nil && delivery != .FAILED {
				delivery_detail = .Unknown
			}
		}

		// Also discard our persisted tombstones from before local hiding.
		if message_hidden(ui.hidden, origin_group, id_str) || (mine && record.deleted) {
			continue
		}

		// Keep legacy app state out of the conversation.
		if class == .Webxdc {continue}

		// System rows use the same mention chips as message bodies.
		// Member additions also keep the subject for the wave button.
		// Without MDK's parsed event a system row has no sentence to show.
		if class == .System {
			if record.group_system == nil {
				continue
			}
			sys := record.group_system
			kind := sys.system_type != nil ? string(sys.system_type) : ""
			subject := sys.subject_account_id_hex != nil ? string(sys.subject_account_id_hex) : ""
			is_add := kind == "member_added" && len(subject) > 0
			msg := Msg_Ui {
				id                = strings.clone(id_str),
				group             = strings.clone(origin_group),
				body              = strings.clone(system_text(profile_client, sys)),
				sys_text          = hold_media ? "" : strings.clone(system_text(client, sys, .Mentions)),
				at                = format_when(record.timeline_at),
				at_full           = format_full(record.timeline_at),
				day               = format_day(record.timeline_at),
				sort_at           = record.timeline_at,
				system            = true,
				membership_change = (kind == "member_added" ||
					kind == "member_removed") && message_origin_view(record).kind == .None,
				read_markable     = timeline_record_markable(record),
			}
			if is_add {
				msg.sys_added_hex = strings.clone(subject)
			}
			append(&ui.messages, msg)
			continue
		}

		origin: Message_Origin
		if !record.deleted {origin = message_origin_view(record)}

		// A shared theme rides its own kind: the body is a toml pack,
		// which renders as an offer card rather than as text. An
		// unparseable one is dropped, not shown half-read.
		if class == .Theme {
			toml := plaintext
			name := theme_offer_name(toml)
			if len(name) == 0 {
				continue
			}
			info := hold_media ? profile_cached(sender) : profile_info(client, sender)
			label := info.name
			if len(label) == 0 {
				label =
					mine ? "you" : hold_media ? sender_label(sender) : profile_label(client, sender)
			}
			if nick := ui.nicknames[sender]; len(nick) > 0 && !mine {
				label = nick
			}
			append(
				&ui.messages,
				Msg_Ui {
					id = strings.clone(id_str),
					group = strings.clone(origin_group),
					sender = strings.clone(label),
					sender_id = strings.clone(sender),
					pic_url = strings.clone(info.pic_url),
					theme_name = strings.clone(name),
					theme_toml = strings.clone(toml),
					theme_swatch = theme_swatches(name, toml),
					at = format_when(record.timeline_at),
					at_full = format_full(record.timeline_at),
					day = format_day(record.timeline_at),
					sort_at = record.timeline_at,
					mine = mine,
					delivery = delivery,
					delivery_detail = delivery_detail,
					origin = message_origin_clone(origin),
				},
			)
			continue
		}

		// Sender label + picture from the kind-0 cache; deterministic alias
		// (or "you") when the profile is unknown. Your private nickname for
		// a peer wins, as it does in People and the peer popup.
		info := hold_media ? profile_cached(sender) : profile_info(client, sender)
		label := info.name
		if len(label) == 0 {
			label =
				mine ? "you" : hold_media ? sender_label(sender) : profile_label(client, sender)
		}
		if nick := ui.nicknames[sender]; len(nick) > 0 && !mine {
			label = nick
		}

		if old, found := previous_ids[key];
		   found &&
		   message_matches(
			   previous[old],
			   record,
			   label,
			   info.pic_url,
			   mine,
			   delivery,
			   delivery_detail,
			   origin,
		   ) {
			msg := previous[old]
			msg.thread_replies = 0
			append(&ui.messages, msg)
			previous[old] = {} // ownership moved into the new snapshot
			continue
		}

		// Other participants' deletions retain their placeholder row.
		parent := record.thread != nil ? string(record.thread.parent_message_id_hex) : ""
		if record.deleted {
			append(
				&ui.messages,
				Msg_Ui {
					id = strings.clone(id_str),
					group = strings.clone(origin_group),
					sender = strings.clone(label),
					sender_id = strings.clone(sender),
					pic_url = strings.clone(info.pic_url),
					at = format_when(record.timeline_at),
					at_full = format_full(record.timeline_at),
					day = format_day(record.timeline_at),
					sort_at = record.timeline_at,
					mine = mine,
					deleted = true,
					thread_of = strings.clone(parent),
					read_markable = timeline_record_markable(record),
				},
			)
			continue
		}

		// MDK supplies the current plaintext for edits and agent item updates.
		body := plaintext
		if record.poll != nil {
			body = string(record.poll.question)
		}

		// The local copy of an in-flight optimistic send: skip it, the
		// pending row is its visual until the ack lands.
		pending_key := [2]string{origin_group, body}
		if sent && class != .Unsupported && !(key in previous_ids) && inflight[pending_key] > 0 {
			inflight[pending_key] -= 1
			continue
		}

		msg := Msg_Ui {
			id                = strings.clone(id_str),
			group             = strings.clone(origin_group),
			kind              = record.kind,
			sender            = strings.clone(label),
			sender_id         = strings.clone(sender),
			pic_url           = strings.clone(info.pic_url),
			at                = format_when(record.timeline_at),
			at_full           = format_full(record.timeline_at),
			day               = format_day(record.timeline_at),
			sort_at           = record.timeline_at,
			mine              = mine,
			read_markable     = timeline_record_markable(record),
			delivery          = delivery,
			delivery_detail   = delivery_detail,
			sent_time_missing = record.agent_item_first_event_missing,
			origin            = message_origin_clone(origin),
		}
		if class == .Unsupported {
			msg.unsupported = true
			msg.event_summary = event_summary(plaintext, record.tags[:record.tags_len])
		} else {
			msg.sticker = sticker_from_record(record)
			msg.body = strings.clone(body)
			if record.edit != nil {msg.edited, msg.edited_at = true, record.edit.edited_at}
			msg.effect = record_effect(record)
		}
		// An invitation shows text without admitting attachments, reactions,
		// or other content that can start a fetch.
		if hold_media {
			if parent != "" {msg.thread_of = strings.clone(parent)}
			append(&ui.messages, msg)
			continue
		}
		// Native poll projections include votes outside the visible page.
		if record.poll != nil {
			poll_project(client, &msg, record.poll)
		}
		if parent != "" {
			msg.thread_of = strings.clone(parent)
			thread_counts[{origin_group, parent}] += 1
		}
		// A burst plays the first time its message is seen, not on every
		// reload (effects.odin keeps the seen set).
		burst_arrive(msg.id, msg.effect, mine, msg.group)
		// Parse visible text when MDK did not supply tokens for this body.
		cover, secret := hidden_message(msg.body)
		msg.secrets = secret_layers(client, secret)
		if old, found := previous_ids[key]; found && previous[old].body == body {
			msg.excerpt = previous[old].excerpt
			for &layer, j in msg.secrets {
				if j < len(previous[old].secrets) {layer.open = previous[old].secrets[j].open}
			}
		}
		if record.poll != nil ||
		   secret != "" ||
		   (client != nil &&
				   (msg.edited ||
						   class == .Agent_Item ||
						   record.kind == KIND_POLL ||
						   record.kind == KIND_THREAD) &&
				   record.content_tokens.blocks_len == 0 &&
				   len(body) > 0) {
			doc: ^marmot.Markdown_Document
			if marmot.parse_markdown(
				   client,
				   strings.clone_to_cstring(cover, context.temp_allocator),
				   &doc,
			   ) ==
			   .OK {
				convert_blocks(
					&msg.blocks,
					doc.blocks,
					doc.blocks_len,
					false,
					([^]u8)(doc.blank_lines_before)[:doc.blank_lines_before_len],
				)
				marmot.markdown_document_free(doc)
			}
			if secret != "" && len(msg.blocks) == 0 {
				append(&msg.blocks, Md_Block_Ui{kind = .Para, text = strings.clone(cover)})
			}
		} else if !msg.unsupported {
			convert_blocks(
				&msg.blocks,
				record.content_tokens.blocks,
				record.content_tokens.blocks_len,
				false,
				([^]u8)(
					record.content_tokens.blank_lines_before,
				)[:record.content_tokens.blank_lines_before_len],
			)
		}
		for j in 0 ..< record.reactions.by_emoji_len {
			entry := &record.reactions.by_emoji[j]
			senders := make([]string, entry.senders_len)
			mine_reaction := false
			for sender, s in entry.senders[:entry.senders_len] {
				senders[s] = strings.clone(string(sender))
				mine_reaction ||= senders[s] == ui.account_ref
			}
			append(
				&msg.reactions,
				Reaction_Ui {
					label = fmt.aprintf("%s %d", string(entry.emoji), entry.count),
					emoji = strings.clone(string(entry.emoji)),
					count = fmt.aprintf("%d", entry.count),
					mine = mine_reaction,
					senders = senders,
				},
			)
		}

		group := record.group_id_hex
		if group == nil {group = strings.clone_to_cstring(group_id, context.temp_allocator)}
		for chip in msg.reactions {
			if code, custom := emoji_shortcode(chip.emoji);
			   custom && custom_tex_by_code(code) == nil {
				reaction_emoji_enqueue(client, account, group, code)
			}
		}
		if msg.unsupported {
			append(&ui.messages, msg)
			continue
		}
		tags := record.tags[:record.tags_len]
		if target := timeline_quote_target(record, parent); target != "" {
			msg.reply_id = strings.clone(target)
			preview := record.reply_preview
			if target !=
			   string(record.reply_to_message_id_hex) {preview = record.body_quote_preview}
			if reply_preview_visible(preview) &&
			   string(preview.message_id_hex) == target &&
			   !message_hidden(ui.hidden, origin_group, target) {
				reply_label := "?"
				if preview.sender != nil {
					reply_label = ui.nicknames[string(preview.sender)]
					if len(reply_label) == 0 {
						reply_label = profile_label(client, string(preview.sender))
					}
				}
				msg.reply_from = strings.clone(reply_label)
				if preview.sender != nil {
					msg.reply_from_id = strings.clone(string(preview.sender))
				}
				msg.reply_text = strings.clone(
					chat_preview(preview.plaintext != nil ? string(preview.plaintext) : ""),
				)
				msg.reply_image = reply_image_load(client, account, group, preview)
				if ref := preview.sticker; ref != nil {
					msg.reply_sticker = {
						strings.clone(string(ref.pack_coordinate)),
						strings.clone(string(ref.shortcode)),
						strings.clone(string(ref.plaintext_sha256)),
					}
				}
			} else {
				msg.reply_text = strings.clone(tr("Original message unavailable"))
			}
		}

		for j in 0 ..< record.media_len {
			outcome := &record.media[j]
			emoji := ""
			if outcome.tag == .ACCEPTED {
				emoji, _ = emoji_tag_code(tags, &outcome.body.accepted.reference)
			}
			media_attach(&msg, client, account, group, outcome, emoji)
		}
		append(&ui.messages, msg)
	}

	// marmot pages arrive in MLS order: epoch first, then time. A commit's
	// system row carries the local time it was processed, so it can sort
	// ahead of messages its epoch holds from days earlier and the day
	// markers flip Today → Sep 24 → Today. Rows render by wall clock;
	// the stable sort keeps MLS order among equal stamps. The read cursor
	// still advances in MLS order, so each row keeps its page position.
	for &msg, i in ui.messages {msg.mls_order = i}
	slice.stable_sort_by(ui.messages[:], proc(a, b: Msg_Ui) -> bool {return a.sort_at < b.sort_at})
	arrived_at := rl.GetTime()
	received := false
	arrivals := 0
	for &msg, i in ui.messages {
		old, found := previous_ids[{msg.group, msg.id}]
		if live_at != {} && !found && msg.id != "" {ui.exhausted_pin = {}}
		if found && previous[old].id != "" {
			// An omitted row has no box to seed its eventual deletion collapse.
			msg.row_height = previous[old].row_height
			if !msg.deleted {
				msg.visible_since, msg.arrived_at, msg.attention =
					previous[old].visible_since, previous[old].arrived_at, previous[old].attention
			}
		}
		if live_at != {} &&
		   !page.has_more_after &&
		   !found &&
		   msg.id != "" &&
		   !msg.mine &&
		   !msg.deleted &&
		   msg.origin.kind == .None &&
		   !ui.blocked[msg.sender_id] {
			if msg.system {
				if msg.membership_change {msg.arrived_at, msg.attention = arrived_at, true}
			} else {
				msg.arrived_at = arrived_at
				cover, _ := hidden_message(msg.body)
				msg.attention = ui.account_ref != "" && text_mentions_me(cover, ui.account_ref)
				if tts_auto(ui, msg.group) &&
				   ui.page == .Chats &&
				   rl.IsWindowFocused() &&
				   ui.stt.file == nil {
					tts_add(ui, cover, queue = true)
				}
				msg.visible_since = live_at
				received = true
				if thread_contains(ui, msg.thread_of, msg.group) {
					arrivals += 1
				} else {
					count_ancestor_arrival(ui, msg.thread_of, msg.group)
				}
			}
		}
		if !found || old != i {
			msg.row_measure = {}
		}
	}

	if received && rl.IsWindowFocused() {play_sound(.Receive)}
	// Incoming messages follow the tail only while the reader is already there.
	// Opening a chat and sending explicitly still reveal the newest message.
	// A refresh over cached rows follows the reader's current position.
	follow := true
	if (!ui.timeline_loading || preserve_scroll) && nendo.current_context() != nil {
		data := nendo.scroll(nendo.id("Timeline"))
		if data.found {
			follow = data.position.y <= -max(data.content.height - data.viewport.height, 0) + 1
		}
	}
	if !follow {
		current_jump_unread(ui)^ += arrivals
	} else if len(ui.messages) > 0 {
		tail := ui.messages[len(ui.messages) - 1]
		ui.scroll_pending ||= !([2]string{tail.group, tail.id} in previous_ids)
	}

	// Fold the collected thread reply counts onto their rows.
	for &m in ui.messages {
		if n, ok := thread_counts[{m.group, m.id}]; ok {
			m.thread_replies = n
		}
	}

	apply_pending_reacts(ui)
	messages_rebind(ui)
}

@(private = "file")
timeline_quote_target :: proc(record: ^marmot.Timeline_Message_Record, parent: string) -> string {
	reply := string(record.reply_to_message_id_hex)
	if record.kind != KIND_THREAD && (parent == "" || reply != parent) {return reply}
	for tag in record.tags[:record.tags_len] {
		if tag.values_len == 0 || string(tag.values[0]) != "q" {continue}
		if record.kind == KIND_THREAD {return tag.values_len >= 2 ? string(tag.values[1]) : ""}
		if tag.values_len >= 2 {return reply}
	}
	return ""
}

// Overlay the in-flight reactions onto the rows just built. An add
// that the reload already confirmed just loses its ghost; an unreact
// still on the wire fades the chip it is about to remove.
apply_pending_reacts :: proc(ui: ^Ui_State) {
	for p in ui.react_pending {
		for &msg in ui.messages {
			if msg.id != p.msg_id || msg.group != p.group {
				continue
			}
			hit := false
			for &chip in msg.reactions {
				if chip.emoji != p.emoji {
					continue
				}
				hit = true
				chip.ghost = !p.remove || chip.mine
			}
			if !hit && !p.remove {
				append(
					&msg.reactions,
					Reaction_Ui {
						label = fmt.aprintf("%s 1", p.emoji),
						emoji = strings.clone(p.emoji),
						count = strings.clone("1"),
						mine = true,
						ghost = true,
					},
				)
			}
			break
		}
	}
}

@(private)
System_Names :: enum {
	Labels,
	Mentions,
}

// Keep known participants even when the authenticated event has no actor.
// Mentions use the existing inline renderer; previews keep labels.
system_text :: proc(
	client: ^marmot.Client,
	ev: ^marmot.Group_System_Event,
	names: System_Names = .Labels,
) -> string {
	actor := ev.actor_display_name != nil ? string(ev.actor_display_name) : ""
	subject := ev.subject_display_name != nil ? string(ev.subject_display_name) : ""
	if len(actor) == 0 &&
	   ev.actor_account_id_hex != nil &&
	   len(string(ev.actor_account_id_hex)) > 0 {
		id := string(ev.actor_account_id_hex)
		actor = client == nil ? sender_label(id) : profile_label(client, id)
	}
	if len(subject) == 0 &&
	   ev.subject_account_id_hex != nil &&
	   len(string(ev.subject_account_id_hex)) > 0 {
		id := string(ev.subject_account_id_hex)
		subject = client == nil ? sender_label(id) : profile_label(client, id)
	}
	if names == .Mentions {
		if ev.actor_account_id_hex != nil {
			if npub := hex_npub(string(ev.actor_account_id_hex)); len(npub) > 0 {
				defer delete(npub)
				actor = fmt.tprintf("nostr:%s", npub)
			}
		}
		if ev.subject_account_id_hex != nil {
			if npub := hex_npub(string(ev.subject_account_id_hex)); len(npub) > 0 {
				defer delete(npub)
				subject = fmt.tprintf("nostr:%s", npub)
			}
		}
	}
	kind := ev.system_type != nil ? string(ev.system_type) : ""
	// A name of only spaces leaves the group unnamed, like MDK's title.
	name := ev.name != nil ? strings.trim_space(string(ev.name)) : ""

	switch {
	case kind == "member_added" && len(actor) > 0 && len(subject) > 0:
		return fmt.tprintf(tr("%s added %s"), actor, subject)
	case kind == "member_added" && len(subject) > 0:
		return fmt.tprintf(tr("%s was added to the group"), subject)
	case kind == "member_removed" && len(actor) > 0 && len(subject) > 0:
		return fmt.tprintf(tr("%s removed %s"), actor, subject)
	case kind == "member_removed" && len(subject) > 0:
		return fmt.tprintf(tr("%s was removed from the group"), subject)
	case kind == "member_left" && len(subject) > 0:
		return fmt.tprintf(tr("%s left the group"), subject)
	case kind == "member_left" && len(actor) > 0:
		return fmt.tprintf(tr("%s left the group"), actor)
	case kind == "admin_added" && len(actor) > 0 && len(subject) > 0:
		return fmt.tprintf(tr("%s made %s an admin"), actor, subject)
	case kind == "admin_added" && len(subject) > 0:
		return fmt.tprintf(tr("%s was made an admin"), subject)
	case kind == "admin_removed" && len(actor) > 0 && len(subject) > 0:
		return fmt.tprintf(tr("%s dismissed %s as admin"), actor, subject)
	case kind == "admin_removed" && len(subject) > 0:
		return fmt.tprintf(tr("%s is no longer an admin"), subject)
	case kind == "group_renamed" && len(actor) > 0 && len(name) > 0:
		return fmt.tprintf(tr("%s renamed the group to %s"), actor, name)
	case kind == "group_renamed" && len(name) > 0:
		return fmt.tprintf(tr("The group was renamed to %s"), name)
	case kind == "group_renamed" && len(actor) > 0:
		return fmt.tprintf(tr("%s removed the group name"), actor)
	case kind == "group_renamed":
		return tr("The group name was removed")
	case kind == "group_avatar_changed" && len(actor) > 0:
		return fmt.tprintf(tr("%s changed the group photo"), actor)
	case kind == "disappearing_timer_changed":
		if ev.has_new_retention_seconds {
			if ev.new_retention_seconds == 0 {
				if len(actor) > 0 {
					return fmt.tprintf(tr("%s turned off disappearing messages"), actor)
				}
				return tr("Disappearing messages were turned off")
			}
			duration := retention_text(ev.new_retention_seconds)
			if len(actor) > 0 {
				return fmt.tprintf(tr("%s set disappearing messages to %s"), actor, duration)
			}
			return fmt.tprintf(tr("Disappearing messages were set to %s"), duration)
		}
		if len(actor) > 0 {
			return fmt.tprintf(tr("%s changed the disappearing message timer"), actor)
		}
	case kind == "group_disbanded" && len(actor) > 0:
		return fmt.tprintf(tr("%s disbanded the group"), actor)
	}
	return ev.text != nil ? string(ev.text) : ""
}

// px above the top of loaded history at which scrolling up fetches the
// next page (handle_chat).
TL_FETCH_MARGIN :: f32(300)


@(private)
timeline_record :: proc(group, msg_id: string) -> ^marmot.Timeline_Message_Record {
	if timeline_page == nil {return nil}
	for &record in timeline_page.messages[:timeline_page.messages_len] {
		if string(record.group_id_hex) == group && string(record.message_id_hex) == msg_id {
			return &record
		}
	}
	return nil
}

@(private)
message_group :: proc(ui: ^Ui_State, source := "") -> string {
	if ui.selected < 0 || ui.selected >= len(ui.chats) {return ""}
	group := ui.chats[ui.selected].group_id
	if notes_unverified(ui, group) {return ""}
	if source == "" || source == group {return group}
	for candidate in notes_sources(ui) {
		if candidate == source {return source}
	}
	return ""
}

@(private)
composer_message_group :: proc(ui: ^Ui_State) -> string {
	if thread_cur(ui) != "" {return message_group(ui, thread_source(ui))}
	return message_group(ui, ui.replying_group)
}

@(private)
timeline_group_matches :: proc(ui: ^Ui_State, group: string) -> bool {
	return group != "" && message_group(ui, group) == group
}

@(private)
message_is_unread_anchor :: proc(ui: ^Ui_State, msg: Msg_Ui) -> bool {
	return(
		ui.unread_mark_id != "" &&
		msg.id == ui.unread_mark_id &&
		(msg.group == "" || msg.group == message_group(ui)) \
	)
}

@(private)
message_scope_key :: proc(group, id: string) -> string {
	return group == "" ? id : fmt.tprintf("%s:%s", group, id)
}

@(private)
message_hidden :: proc(hidden: map[string]bool, group, id: string) -> bool {
	if len(hidden) == 0 {return false}
	if hidden[id] {return true} 	// Entries written before hides carried a group.
	if group == "" {return false}
	key: [129]u8
	n := len(group) + 1 + len(id)
	if n > len(key) {return hidden[message_scope_key(group, id)]}
	copy(key[:], transmute([]u8)group)
	key[len(group)] = ':'
	copy(key[len(group) + 1:], transmute([]u8)id)
	return hidden[string(key[:n])]
}

@(private)
message_hide :: proc(ui: ^Ui_State, group, id: string) {
	key := message_scope_key(group, id)
	if !ui.hidden[key] {ui.hidden[strings.clone(key)] = true}
}

// Pretty-print one record's projection of the inner app event.
// Shared by the event inspectors and HTML transcript export.
record_json :: proc(
	record: ^marmot.Timeline_Message_Record,
	allocator := context.allocator,
) -> string {
	str :: proc(c: cstring) -> string {
		return c != nil ? string(c) : ""
	}
	tags := make([dynamic][]string, context.temp_allocator)
	for j in 0 ..< record.tags_len {
		tag := &record.tags[j]
		values := make([]string, tag.values_len, context.temp_allocator)
		for k in 0 ..< tag.values_len {
			values[k] = str(tag.values[k])
		}
		append(&tags, values)
	}
	// Spaces, not tabs: the mono font has no tab glyph.
	data, err := json.marshal(struct {
			message_id_hex, source_message_id_hex:      string,
			kind:                                       u64,
			direction, group_id_hex, sender, plaintext: string,
			tags:                                       [][]string,
			timeline_at, received_at:                   u64,
			reply_to_message_id_hex:                    string,
			media_json:                                 string,
			deleted:                                    bool,
			deleted_by_message_id_hex:                  string,
			invalidation_status:                        string,
		} {
			message_id_hex = str(record.message_id_hex),
			source_message_id_hex = str(record.source_message_id_hex),
			kind = record.kind,
			direction = str(record.direction),
			group_id_hex = str(record.group_id_hex),
			sender = str(record.sender),
			plaintext = str(record.plaintext),
			tags = tags[:],
			timeline_at = record.timeline_at,
			received_at = record.received_at,
			reply_to_message_id_hex = str(record.reply_to_message_id_hex),
			media_json = str(record.media_json),
			deleted = record.deleted,
			deleted_by_message_id_hex = str(record.deleted_by_message_id_hex),
			invalidation_status = str(record.invalidation_status),
		}, json.Marshal_Options{pretty = true, use_spaces = true, spaces = 2}, context.temp_allocator)
	if err != nil {
		return strings.clone("Couldn't serialize the event. Please try again.", allocator)
	}
	return strings.clone(string(data), allocator)
}

// Archived chats: same call as the rail with include_archived, kept
// to only the archived rows.
load_archived :: proc(client: ^marmot.Client, ui: ^Ui_State) {
	job := account_job_new(ui, client, .Read_Archived)
	if job == nil {return}
	job.chat_list.client = client
	job.chat_list.account = strings.clone_to_cstring(ui.account_ref)
	job.chat_list.include_archived = true
	chat_list_revision += 1
	job.chat_list.revision = chat_list_revision
	chat_list_snapshot(&job.chat_list, ui)
	account_job_start(job)
}

// Display labels alphabetically, blank labels last; key is
// the lowercased name (also the filter haystack), idx the ui.contacts
// position. Temp-allocated, rebuilt per frame.
Contact_Order :: struct {
	key:     string,
	idx:     int,
	unnamed: bool,
}

// Local nickname when set, else the published/directory name.
contact_label :: proc(ui: ^Ui_State, c: Contact_Ui) -> string {
	if nick, ok := ui.nicknames[c.id_hex]; ok && len(nick) > 0 {
		return nick
	}
	// A placeholder name upgrades to the cached profile name once it lands;
	// a lookup only, since this runs for every contact on every frame.
	if c.name == "" || c.name == alias_of(c.id_hex) {return sender_label(c.id_hex)}
	return c.name
}

contact_order :: proc(ui: ^Ui_State, contacts: []Contact_Ui) -> []Contact_Order {
	rows := make([]Contact_Order, len(contacts), context.temp_allocator)
	for contact, i in contacts {
		label := contact_label(ui, contact)
		// No real name yet (empty, or only the generated alias): file it
		// after the named contacts, in its stored order.
		unnamed := label == "" || label == alias_of(contact.id_hex)
		key := unnamed ? contact.name : label
		rows[i] = {strings.to_lower(key, context.temp_allocator), i, unnamed}
	}
	slice.sort_by(rows, proc(a, b: Contact_Order) -> bool {
		if a.unnamed != b.unnamed {return !a.unnamed}
		return a.key < b.key
	})
	return rows
}

// "npub136lfe...gfasl4" tail for tight row corners.
npub_tail :: proc(npub: string) -> string {
	if len(npub) <= 24 {
		return npub
	}
	return fmt.tprintf("%s...%s", npub[:10], npub[len(npub) - 6:])
}

// The account's contacts (its saved NIP-02 follows) and, for each, the
// chats in `chats` they share with the account. Touches no UI state, so
// it runs on workers.
@(private)
contacts_read :: proc(
	client: ^marmot.Client,
	account: string,
	chats: []Common_Group,
	out: ^[dynamic]Contact_Ui,
) -> bool {
	timing_start := time.tick_now()
	defer local_timing_end(.contacts_load, timing_start)
	indices := make(map[string]int, allocator = context.temp_allocator)
	if !load_follows(client, account, out, &indices) {return false}
	account_c := strings.clone_to_cstring(account, context.temp_allocator)
	for chat in chats {
		members: ^marmot.Group_Member_Record_List
		group := strings.clone_to_cstring(chat.id, context.temp_allocator)
		if marmot.group_members(client, account_c, group, &members) != .OK {
			continue
		}
		defer marmot.app_group_member_record_list_free(members)

		contact_groups(out^[:], account, chat, members.items[:members.len], indices)
	}
	return true
}

// Shared membership enriches saved contacts without creating new ones.
@(private)
contact_groups :: proc(
	contacts: []Contact_Ui,
	account: string,
	chat: Common_Group,
	members: []marmot.Group_Member_Record,
	indices: map[string]int,
) {
	for member in members {
		if member.member_id_hex == nil {
			continue
		}
		id := string(member.member_id_hex)
		if id == "" || strings.equal_fold(id, account) {continue}
		if index, ok := indices[id]; ok {
			append(
				&contacts[index].groups,
				Common_Group{strings.clone(chat.id), strings.clone(chat.title), len(members)},
			)
		}
	}
}

// Only the account's explicitly saved NIP-02 follows are contacts.
@(private = "file")
load_follows :: proc(
	client: ^marmot.Client,
	account: string,
	out: ^[dynamic]Contact_Ui,
	indices: ^map[string]int,
) -> bool {
	follows: ^marmot.String_List
	account_c := strings.clone_to_cstring(account, context.temp_allocator)
	if marmot.account_follows(client, account_c, &follows) != .OK {return false}
	if follows == nil {return true}
	defer marmot.string_list_free(follows)

	for i in 0 ..< follows.len {
		if follows.items[i] == nil {
			continue
		}
		id := string(follows.items[i])
		if id == account {
			continue // following yourself is not a contact
		}
		if _, exists := indices[id]; exists {
			continue
		}
		indices[strings.clone(id, context.temp_allocator)] = len(out^)

		name := profile_fallback(id)
		resolved: cstring
		if marmot.display_name(client, follows.items[i], &resolved) == .OK &&
		   resolved != nil &&
		   len(string(resolved)) > 0 {
			name = string(resolved)
		}
		npub_str: string
		npub_c: cstring
		if marmot.npub(client, follows.items[i], &npub_c) == .OK && npub_c != nil {
			npub_str = strings.clone(string(npub_c))
			marmot.string_free(npub_c)
		}
		// Workers must not touch the UI-owned profile cache or its queue.
		picture: string
		meta: ^marmot.User_Profile_Metadata
		if marmot.user_profile(client, follows.items[i], &meta) == .OK && meta != nil {
			if meta.picture != nil {picture = strings.clone(string(meta.picture))}
			marmot.user_profile_metadata_free(meta)
		}
		append(
			out,
			Contact_Ui {
				id_hex = strings.clone(id),
				name = strings.clone(name),
				pic_url = picture,
				npub = npub_str,
			},
		)
		marmot.string_free(resolved)
	}
	return true
}

// The kind-0 `name` as a username, or "" when it only repeats the display
// name. Clients, this one included, write "Witty Hare" to both fields for
// NIP-24, and "@Witty Hare" is not a handle.
@(private)
profile_handle :: proc(name, display_name, shown: string) -> string {
	if name == display_name || name == shown {
		return ""
	}
	if strings.index_proc(name, unicode.is_space) >= 0 {
		return ""
	}
	return name
}

@(private)
read_own_profile :: proc(client: ^marmot.Client, account: cstring, p: ^Profile_Ui) {
	timing_start := time.tick_now()
	defer local_timing_end(.profile_load, timing_start)

	npub: cstring
	if marmot.npub(client, account, &npub) == .OK && npub != nil {
		p.npub = strings.clone(string(npub))
		marmot.string_free(npub)
	}
	name: cstring
	if marmot.display_name(client, account, &name) == .OK && name != nil {
		p.name = strings.clone(string(name))
		marmot.string_free(name)
	}

	meta: ^marmot.User_Profile_Metadata
	if marmot.user_profile(client, account, &meta) == .OK && meta != nil {
		p.username = strings.clone(
			profile_handle(string(meta.name), string(meta.display_name), p.name),
		)
		p.about = strings.clone(string(meta.about))
		p.nip05 = strings.clone(string(meta.nip05))
		p.lud16 = strings.clone(string(meta.lud16))
		p.pic_set = meta.picture != nil && len(string(meta.picture)) > 0
		marmot.user_profile_metadata_free(meta)
	}

	relays: ^marmot.String_List
	if marmot.account_nip65_relays(client, account, &relays) == .OK && relays != nil {
		for i in 0 ..< relays.len {
			append(&p.nip65, strings.clone(string(relays.items[i])))
		}
		marmot.string_list_free(relays)
	}
	inbox: ^marmot.String_List
	if marmot.account_inbox_relays(client, account, &inbox) == .OK && inbox != nil {
		for i in 0 ..< inbox.len {
			append(&p.inbox, strings.clone(string(inbox.items[i])))
		}
		marmot.string_list_free(inbox)
	}
	p.loaded = true
}

// Nav clicks, settings chips, profile actions, account switching.
