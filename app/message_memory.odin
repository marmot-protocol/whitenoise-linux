package main

import marmot "../marmot"
import "core:mem"
import "core:strings"
import rl "sdlrl"

// A reload may run inside a click handler. Keep the previous rows alive
// until every handler and render command for that frame has finished.
@(private)
retired_messages: [dynamic]Msg_Ui

// Ordinary immutable text rows are the common case. Mutable projections
// (edits, reactions, replies, media, polls) retain the full conversion path.
@(private)
message_matches :: proc(
	old: Msg_Ui,
	record: ^marmot.Timeline_Message_Record,
	label, picture: string,
	mine: bool,
	delivery: marmot.Delivery_State,
	delivery_detail: Delivery_Detail,
	origin: Message_Origin,
) -> bool {
	if record.kind != KIND_CHAT_MESSAGE ||
	   record.deleted ||
	   record.edit != nil ||
	   record.thread != nil ||
	   old.deleted ||
	   old.edited ||
	   old.system ||
	   old.effect != 0 ||
	   old.thread_of != "" ||
	   len(old.poll_opts) != 0 ||
	   old.theme_name != "" ||
	   record.tags_len != 0 ||
	   record.media_len != 0 ||
	   len(old.attachments) != 0 ||
	   record.reactions.by_emoji_len != 0 ||
	   len(old.reactions) != 0 ||
	   record.reply_to_message_id_hex != nil ||
	   record.reply_preview != nil ||
	   old.reply_id != "" {
		return false
	}
	if old.body != string(record.plaintext) ||
	   old.sender_id != string(record.sender) ||
	   old.sender != label ||
	   old.pic_url != picture ||
	   old.mine != mine ||
	   old.delivery != delivery ||
	   old.delivery_detail != delivery_detail ||
	   old.origin != origin {
		return false
	}
	// Time/date preferences and midnight can change labels without a wire update.
	context.allocator = context.temp_allocator
	return(
		old.at == format_when(record.timeline_at) &&
		old.at_full == format_full(record.timeline_at) &&
		old.day == format_day(record.timeline_at) \
	)
}

@(private)
blocks_free :: proc(blocks: [dynamic]Md_Block_Ui) {
	for block in blocks {
		mem.zero_slice(transmute([]u8)block.text)
		delete(block.text)
		delete(block.fonts)
		links_free(block.links)
		delete(block.timestamps)
		delete(block.alignments)
		delete(block.code_kinds)
		for row in block.cell_fonts {
			for fonts in row {delete(fonts)}
			delete(row)
		}
		delete(block.cell_fonts)
		for row in block.cell_links {
			for links in row {links_free(links)}
			delete(row)
		}
		delete(block.cell_links)
		for row in block.cells {
			for cell in row {
				mem.zero_slice(transmute([]u8)cell)
				delete(cell)
			}
			delete(row)
		}
		delete(block.cells)
	}
	delete(blocks)
}

// Clone only the destinations belonging to a retained visible-text slice.
@(private)
links_clone :: proc(
	links: []Inline_Link,
	lo: int = 0,
	hi: int = max(int),
) -> [dynamic]Inline_Link {
	copy: [dynamic]Inline_Link
	for link in links {
		if link.end <= lo || link.start >= hi {continue}
		append(
			&copy,
			Inline_Link {
				start = max(link.start, lo) - lo,
				end = min(link.end, hi) - lo,
				url = strings.clone(link.url),
				policy = {link.policy.in_app, strings.clone(link.policy.confirm_site)},
			},
		)
	}
	return copy
}

@(private)
links_free :: proc(links: [dynamic]Inline_Link) {
	for link in links {
		mem.zero_slice(transmute([]u8)link.url)
		delete(link.url)
		mem.zero_slice(transmute([]u8)link.policy.confirm_site)
		delete(link.policy.confirm_site)
	}
	delete(links)
}

@(private)
message_origin_clone :: proc(origin: Message_Origin) -> Message_Origin {
	if origin.kind != .Device {return origin}
	return {origin.kind, strings.clone(origin.slot), strings.clone(origin.label)}
}

@(private)
message_free :: proc(msg: Msg_Ui) {
	sticker_ref_free(msg.sticker)
	sticker_ref_free(msg.reply_sticker)
	for value in ([]string{msg.id, msg.group, msg.sender, msg.sender_id, msg.pic_url, msg.body, msg.event_summary.title, msg.event_summary.description, msg.event_summary.details, msg.reply_from, msg.reply_from_id, msg.reply_text, msg.reply_id, msg.reply_image, msg.at, msg.at_full, msg.day, msg.sys_text, msg.sys_added_hex, msg.theme_name, msg.theme_toml, msg.thread_of, msg.origin.slot, msg.origin.label}) {
		mem.zero_slice(transmute([]u8)value)
		delete(value)
	}
	blocks_free(msg.blocks)
	for secret in msg.secrets {
		blocks_free(secret.blocks)
	}
	delete(msg.secrets)
	for reaction in msg.reactions {
		delete(reaction.label)
		delete(reaction.emoji)
		delete(reaction.count)
		for sender in reaction.senders {delete(sender)}
		delete(reaction.senders)
	}
	delete(msg.reactions)
	for opt in msg.poll_opts {
		delete(opt.id)
		delete(opt.label)
		blocks_free(opt.blocks)
	}
	delete(msg.poll_opts)
	// Full-size views belong to the session caches.
	for slot in msg.attachments {
		delete(slot.name)
		delete(slot.key)
		if slot.thumb != nil {
			rl.UnloadTexture(slot.thumb.tex)
			free(slot.thumb)
		}
	}
	delete(msg.attachments)
}

@(private)
messages_collect :: proc() {
	for msg in retired_messages {
		message_free(msg)
	}
	clear(&retired_messages)
}

// These IDs borrow row storage across frames. Rebind before retiring it.
@(private)
messages_rebind :: proc(ui: ^Ui_State) {
	del_seen_collect(ui.messages[:])
	reacting := ui.picker_target != ""
	details := ui.reaction_details_id != ""
	for targets in ([][2]^string{{&ui.picker_target, &ui.picker_target_group}, {&ui.reaction_details_id, &ui.reaction_details_group}}) {
		id, group := targets[0]^, targets[1]^
		targets[0]^, targets[1]^ = "", ""
		if id == "" {continue}
		for msg in ui.messages {
			if msg.id == id && msg.group == group {
				targets[0]^, targets[1]^ = msg.id, msg.group
				break
			}
		}
	}
	// The message a reaction picker was opened on left the timeline: close
	// it rather than let the next pick fall through to the composer.
	if reacting && ui.picker_target == "" && ui.picker_open {
		close_picker(ui)
	}
	if details && ui.reaction_details_id == "" {reaction_modal_close(ui)}
}
