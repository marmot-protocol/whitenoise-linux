// Forward picker.
// "Forward" in the message context menu opens a destination-chat
// picker with a live name filter; picking a chat re-sends the body
// through the optimistic send pipeline (grayed pending row in the
// target chat, tap-to-retry on failure), and attachments are
// downloaded and decoded off-thread, then re-encrypted for the
// target group by the upload worker.
package main

import "core:math"

import "core:fmt"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

// Shared destination picker for forwarding, theme sharing and inviting
// a direct-chat peer through an existing group's member form.
Fwd_Kind :: enum {
	Message,
	Theme,
	Add_Member,
}

@(private = "file")
FWD_ROW_H :: f32(44)

@(private)
Fwd_Row_Hit :: struct {
	index, key_end: int,
}

@(private = "file")
fwd_visible :: proc(ui: ^Ui_State, index: int, filter: string, title: ^strings.Builder) -> bool {
	chat := &ui.chats[index]
	older_note :=
		ui.notes_primary != "" &&
		chat.group_id != ui.notes_primary &&
		notes_have_group(ui, chat.group_id)
	if chat.pending ||
	   chat.reinitialized ||
	   older_note ||
	   (ui.fwd_kind == .Message && index == ui.selected) {
		return false
	}
	if ui.fwd_kind == .Add_Member && chat.conversation_kind != .GROUP {return false}
	if filter == "" {return true}
	strings.builder_reset(title)
	for r in chat.title {strings.write_rune(title, unicode.to_lower(r))}
	return strings.contains(strings.to_string(title^), filter)
}

@(private)
fwd_destinations :: proc(ui: ^Ui_State) -> []int {
	filter := strings.to_lower(string(ui.fwd_filter[:]), context.temp_allocator)
	title := strings.builder_make(context.temp_allocator)
	destinations := make([dynamic]int, 0, len(ui.chats), context.temp_allocator)
	for _, i in ui.chats {
		if fwd_visible(ui, i, filter, &title) {append(&destinations, i)}
	}
	return destinations[:]
}

forward_modal :: proc(ui: ^Ui_State) {
	clear(&ui.fwd_hit_rows)
	clear(&ui.fwd_hit_keys)
	if nendo.box(nendo.id("FwdModal"))(
	{
		width = nendo.fixed(modal_w(nendo.id("FwdModal"), 440)),
		height = nendo.fit(max = modal_h(480)),
		direction = .Column,
		padding = nendo.pad(20),
		gap = 12,
		color = CARD,
		radius = rr(16),
		border = {color = CARD_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			z = 13,
			offset = {0, rise(nendo.id("FwdModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
	},
	) {
		if nendo.box(nendo.id("FwdHead"))({width = nendo.grow(), align = {y = .Center}}) {
			nendo.text(
				ui.fwd_kind == .Add_Member ? tr("Add to group") : ui.fwd_kind == .Theme ? tr("Share theme with") : tr("Forward to"),
				{font = FONT_TITLE, size = 20, color = TEXT},
			)
			if nendo.box(nendo.id("FwdHeadGap"))({width = nendo.grow()}) {}
			if nendo.box(nendo.id("FwdClose"))(
			{
				width = nendo.fixed(tap_size() ? tap_min() : 26),
				height = nendo.fixed(tap_size() ? tap_min() : 26),
				align = {x = .Center, y = .Center},
				color = hovered() ? HOVER : {},
				radius = rr(7),
			},
			) {
				nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 12, color = TEXT_DIM})
			}
		}

		if ui.fwd_kind == .Message {
			if source := forward_source(ui); source >= 0 {
				msg := ui.messages[source]
				line := msg_preview(msg)
				if line == "" && len(msg.attachments) > 0 {
					line = msg.attachments[0].name
					if line == "" {line = tr("Attachment")}
				}
				if nendo.box(nendo.id("FwdSubject"))(
				{
					width = nendo.grow(),
					padding = nendo.pad(10),
					color = ROW_BG,
					radius = rr(8),
					clip = {x = true},
				},
				) {
					nendo.text(
						text_ellipsis(
							line,
							modal_w(nendo.id("FwdModal"), 440) - 60,
							FONT_BODY,
							13,
						),
						{font = FONT_BODY, size = 13, color = TEXT, wrap = .None},
					)
				}
			}
		}

		if nendo.box(nendo.id("FwdFilter"))(
		{
			width = nendo.grow(),
			height = nendo.fixed(tap_size() ? tap_min() : 36),
			padding = {left = 12, right = 12},
			align = {y = .Center},
			color = ROW_BG,
			radius = rr(8),
			border = {color = ui.focus == .Fwd ? ACCENT : FIELD_BORDER, width = bw()},
		},
		) {
			field_text(
				ui,
				"FwdFilter",
				&ui.fwd_filter,
				tr("Filter chats"),
				ui.focus == .Fwd,
				13,
				TEXT_LO,
			)
		}

		destinations := fwd_destinations(ui)
		list := nendo.id(len(destinations) == 0 ? "FwdEmptyList" : "FwdList")
		defer scrollbar(list, 14) // the modal floats at 13
		if nendo.box(list)(
		{
			width = nendo.grow(),
			height = nendo.fit(max = max(FWD_ROW_H, min(320, modal_h(480) - 152))),
			direction = .Column,
			clip = {y = true, scroll = true},
		},
		) {
			if len(destinations) == 0 {
				if nendo.box(nendo.id("FwdEmpty"))(
				{
					width = nendo.grow(),
					padding = {left = 10, right = 10, top = 16, bottom = 16},
					align = {x = .Center},
				},
				) {
					nendo.text(
						len(ui.fwd_filter) > 0 ? tr("No chats match your filter.") : ui.fwd_kind == .Add_Member ? tr("You have no groups to add this person to.") : ui.fwd_kind == .Message ? tr("You have no other chats to forward this to.") : tr("You have no chats to share this with."),
						{font = FONT_BODY, size = 13, color = TEXT_DIM},
					)
				}
				return
			}

			rows := nendo.virtual_rows(nendo.id("FwdRows"), len(destinations), FWD_ROW_H, gap = 2)
			for i in destinations[rows.first:rows.end] {
				chat := &ui.chats[i]
				append(&ui.fwd_hit_keys, chat.group_id)
				append(&ui.fwd_hit_rows, Fwd_Row_Hit{i, len(ui.fwd_hit_keys)})
				if nendo.box(nendo.id("FwdRow", u32(i)))(
				{
					width = nendo.grow(),
					height = nendo.fixed(FWD_ROW_H),
					padding = {left = 10, right = 10},
					gap = 10,
					align = {y = .Center},
					color = hovered() ? HOVER : {},
					radius = rr(8),
				},
				) {
					avatar("FwdAvatar", u32(i), chat.avatar_key, chat.title, 30, chat_pic(chat^))
					if nendo.box(nendo.id_local("FwdTitle"))(
					{width = nendo.grow(), clip = {x = true}},
					) {
						nendo.text(
							chat.title,
							{font = FONT_TITLE, size = 13, color = TEXT, wrap = .None},
						)
					}
				}
			}
		}
	}
}

// Pending_Send owns the snapshot until preparation finishes or its failed row
// is deleted. Workers never borrow the timeline page or a chat-list index.
Forward_Job :: struct {
	client:          ^marmot.Client,
	account, source: cstring,
	refs:            []marmot.Media_Attachment_Reference,
	emoji:           []string, // NIP-30 shortcode per ref, "" for ordinary attachments
	emoji_set:       []string, // the set address its emoji tag names, ""
	invalid:         bool,
	mutex:           sync.Mutex,
	done, ok:        bool,
	atts:            [dynamic]Pending_Att,
	images:          [dynamic]rl.Image,
}

@(private)
forward_source :: proc(ui: ^Ui_State) -> int {
	if !timeline_group_matches(ui, ui.fwd_source) {return -1}
	for msg, i in ui.messages {
		if msg.id == ui.fwd_msg && msg.group == ui.fwd_source {return i}
	}
	return -1
}

@(private)
forward_snapshot :: proc(ui: ^Ui_State, client: ^marmot.Client) -> ^Forward_Job {
	job := new(Forward_Job)
	job.client = client
	job.account = strings.clone_to_cstring(ui.account_ref)
	job.source = strings.clone_to_cstring(ui.fwd_source)
	job.invalid = true
	if !timeline_group_matches(ui, ui.fwd_source) {return job}
	if record := timeline_record(ui.fwd_source, ui.fwd_msg); record != nil && !record.deleted {
		job.invalid = record.media_len == 0
		job.refs = make([]marmot.Media_Attachment_Reference, record.media_len)
		job.emoji = make([]string, record.media_len)
		job.emoji_set = make([]string, record.media_len)
		for &r, i in job.refs {
			ref := media_reference(record, i)
			if ref == nil {job.invalid = true; continue}
			code, set := emoji_tag_code(record.tags[:record.tags_len], ref)
			job.emoji[i], job.emoji_set[i] = strings.clone(code), strings.clone(set)
			r = media_ref_clone(ref)
		}
	}
	return job
}

@(private)
forward_payload_clear :: proc(job: ^Forward_Job) {
	for a in job.atts {
		delete(a.name); delete(a.dim); delete(a.data); delete(a.emoji); delete(a.emoji_set)
	}
	delete(job.atts); job.atts = {}
	for image in job.images {if image.data != nil {rl.UnloadImage(image)}}
	delete(job.images); job.images = {}
}

@(private)
forward_free :: proc(job: ^Forward_Job) {
	if job == nil {return}
	forward_payload_clear(job)
	for &r in job.refs {media_ref_free(&r)}
	for code in job.emoji {delete(code)}
	for set in job.emoji_set {delete(set)}
	delete(job.emoji); delete(job.emoji_set)
	delete(job.refs); delete(job.account); delete(job.source); free(job)
}

@(private)
forward_attachment :: proc(
	result: ^marmot.Media_Download_Result,
	dim, emoji, emoji_set: string,
) -> Pending_Att {
	verification := &result.verification
	name := string(verification.file_name)
	bytes := result.plaintext[:result.plaintext_len]
	att := Pending_Att {
		media_type = verified_attachment_mime(verification.kind),
		data       = make([]u8, result.plaintext_len),
		dim        = strings.clone(dim),
		emoji      = strings.clone(emoji),
		emoji_set  = strings.clone(emoji_set),
	}
	copy(att.data, bytes)
	if verification.kind == .ZIP &&
	   verification.open_class == .ARCHIVE &&
	   is_xdc_name(strings.to_lower(string(result.file_name), context.temp_allocator)) {
		if arc := xdc_archive_open(bytes); arc != nil {
			arc.data = nil
			arc_view_free(arc)
			att.name = strings.concatenate({strings.trim_suffix(name, ".zip"), ".xdc"})
			return att
		}
	}
	att.name = strings.clone(name != "" ? name : "attachment")
	return att
}

@(private)
forward_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer free_all(context.temp_allocator)
	job := (^Forward_Job)(t.data)
	defer {
		sync.lock(&job.mutex); job.done = true; sync.unlock(&job.mutex)
		frame_wake()
	}
	if job.invalid {return}
	for &reference, i in job.refs {
		result: ^marmot.Media_Download_Result
		if marmot.download_media(job.client, job.account, job.source, &reference, &result) != .OK {
			fmt.eprintfln("forward: download failed: %s", marmot.last_error())
			forward_payload_clear(job)
			return
		}
		att := forward_attachment(result, string(reference.dim), job.emoji[i], job.emoji_set[i])
		marmot.media_download_result_free(result)
		image: rl.Image
		if strings.has_prefix(att.media_type, "image/") && len(att.data) <= 64 * 1024 * 1024 {
			image = rl.LoadImageFromMemory(
				"",
				raw_data(att.data),
				i32(len(att.data)),
				4096,
				64 * 1024 * 1024,
			)
			if image.data != nil {
				if att.dim == "" {att.dim = fmt.aprintf("%dx%d", image.width, image.height)}
				image = image_fit(image, STICKER_PX)
			}
		}
		append(&job.atts, att); append(&job.images, image)
	}
	job.ok = true
}

@(private)
forward_start :: proc(p: ^Pending_Send) {
	job := p.forward
	job.done, job.ok = false, false
	p.sending_since = time.tick_now()
	t := thread.create(forward_worker)
	t.data = job
	append(&send_threads, t)
	thread.start(t)
}

// Keep one preparation row until every attachment is ready. No text is sent
// on a partial download failure; retry still owns the original source refs.
@(private)
drain_forwards :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	offline_changed := false
	for i := len(ui.pending) - 1; i >= 0; i -= 1 {
		p := &ui.pending[i]
		job := p.forward
		if job == nil || p.failed {continue}
		sync.lock(&job.mutex); done := job.done; sync.unlock(&job.mutex)
		if !done {continue}
		if !p.dismissed && !p.purged && account_send_paused(ui, p.account_ref) {continue}
		if !pending_send_owner_available(ui, p^) {
			forward_settled(ui, p, .Cancelled)
			free_pending(p)
			ordered_remove(&ui.pending, i)
			continue
		}
		p.group_read_only = pending_send_read_only(ui, p^)
		if !job.ok {
			p.failed = true
			if !p.group_read_only && p.account_ref == ui.account_ref {
				send_failure_notice(ui, strings.clone(tr("Couldn't forward. Please try again.")))
			}
			continue
		}
		p.atts = job.atts; job.atts = {}
		for &att, j in p.atts {
			image := job.images[j]
			// Emoji draw inline, never as pending thumbnails.
			if image.data == nil || att.emoji != "" {continue}
			att.tex = new(rl.Texture2D)
			is_sticker :=
				p.sticker.sha != "" && p.sticker.sha == string(job.refs[j].plaintext_sha256)
			att.tex^ = is_sticker ? sticker_texture_load(image) : rl.LoadTextureFromImage(image)
		}
		forward_free(job); p.forward = nil
		if p.group_read_only {
			p.failed = true
			offline_changed = true
			continue
		}
		// Text and album remain separate sends, with the effect on the album.
		// Emoji images go with the text whose :code: they draw (NIP-30 tags
		// on the same kind-9); an all-emoji forward stays one send.
		all_emoji := len(p.atts) > 0
		for att in p.atts {all_emoji &&= att.emoji != ""}
		text: Pending_Send
		if p.body != "" && !all_emoji {
			send_ticket += 1
			text = Pending_Send {
				ticket            = send_ticket,
				visible_since     = p.visible_since,
				group_id          = strings.clone(p.group_id),
				account_ref       = strings.clone(p.account_ref),
				sender            = strings.clone(p.sender),
				forward_title     = strings.clone(p.forward_title),
				forward_ticket    = p.forward_ticket,
				forward_cancelled = p.forward_cancelled,
				body              = p.body,
			}
			p.body = ""
			for j := 0; j < len(p.atts); {
				if p.atts[j].emoji == "" {j += 1; continue}
				append(&text.atts, p.atts[j])
				ordered_remove(&p.atts, j)
			}
		}
		if text.ticket != 0 {
			spawn_send(ui, client, &text)
		}
		spawn_send(ui, client, p)
		if text.ticket != 0 {
			append(&ui.pending, text)
		}
	}
	if offline_changed {save_offline(ui)}
}

do_forward :: proc(ui: ^Ui_State, client: ^marmot.Client, dest: int) {
	index := forward_source(ui)
	if index < 0 || dest < 0 || dest >= len(ui.chats) || ui.chats[dest].reinitialized {return}
	if new_send_paused(ui) {return}
	msg := ui.messages[index]
	if msg.body == "" && len(msg.attachments) == 0 && msg.sticker.pack == "" {return}
	info := profile_info(client, ui.account_ref)
	send_ticket += 1
	p := Pending_Send {
		ticket         = send_ticket,
		visible_since  = time.tick_now(),
		group_id       = strings.clone(ui.chats[dest].group_id),
		account_ref    = strings.clone(ui.account_ref),
		forward_title  = strings.clone(ui.chats[dest].title),
		forward_ticket = send_ticket,
		sender         = strings.clone(info.name != "" ? info.name : "you"),
		body           = strings.clone(msg.body),
		effect         = msg.effect,
	}
	// MDK resends a pack sticker by its exact reference; older pack sticker
	// messages also carried the art as an attachment, which is not resent.
	// A personal sticker is its attachment, so it is forwarded with it.
	p.sticker = sticker_ref_clone(msg.sticker)
	if msg.sticker.pack == "" && len(msg.attachments) > 0 {
		p.forward = forward_snapshot(ui, client)
	}
	append(&ui.pending, p)
	spawn_send(ui, client, &ui.pending[len(ui.pending) - 1])
}

@(private)
Forward_Outcome :: enum {
	Sent,
	Cancelled,
}

// Text and media can acknowledge separately. Confirm only the final part,
// and never claim a complete forward after any part was cancelled.
@(private)
forward_settled :: proc(ui: ^Ui_State, part: ^Pending_Send, outcome: Forward_Outcome) {
	if part.forward_ticket == 0 {return}
	waiting := false
	for &other in ui.pending {
		if other.ticket == part.ticket || other.forward_ticket != part.forward_ticket {continue}
		waiting = true
		if outcome == .Cancelled {other.forward_cancelled = true}
	}
	if !waiting &&
	   outcome == .Sent &&
	   !part.forward_cancelled &&
	   part.account_ref == ui.account_ref {
		toast(ui, fmt.tprintf(tr("Forwarded to %s."), part.forward_title))
	}
}

// The destination need not be open. Keep its forwarding status in the shell
// through download, upload and failure, even while the user changes chats.
@(private)
forward_progress :: proc(ui: ^Ui_State) {
	chosen := -1
	for p, i in ui.pending {
		if p.forward_title == "" || !pending_in_workspace(ui, p, p.group_id) {continue}
		if chosen < 0 || (ui.pending[chosen].failed && !p.failed) {chosen = i}
	}
	if chosen < 0 {return}
	p := ui.pending[chosen]
	if nendo.box(nendo.id("ForwardProgress"))(
	{width = nendo.grow(), padding = nendo.pad(8), gap = 8, align = {y = .Center}, color = CARD},
	) {
		read_only := (p.failed || p.queued) && pending_send_read_only(ui, p)
		failed := p.failed || read_only
		label: string
		switch {
		case read_only:
			label = tr("Couldn't forward to %s. This chat is read-only.")
		case p.failed:
			label = tr("Couldn't forward to %s. Open the chat to retry.")
		case p.forward != nil:
			label = tr("Preparing attachments for %s…")
		case:
			label = tr("Forwarding to %s…")
		}
		nendo.text(
			fmt.tprintf(label, p.forward_title),
			{font = FONT_BODY, size = 12, color = failed ? DANGER : TEXT_DIM},
		)
		if !failed {
			anim_moving += 1
			if nendo.box(nendo.id("ForwardTrack"))(
			{width = nendo.fixed(100), height = nendo.fixed(3), color = FIELD_BORDER},
			) {
				if nendo.box(nendo.id("ForwardBar"))(
				{
					width = nendo.fixed(24),
					height = nendo.fixed(3),
					color = ACCENT,
					floating = {
						attach_to = .Parent,
						offset = {f32(38 * (1 + f32(math.sin(rl.GetTime() * 4)))), 0},
					},
				},
				) {}
			}
		}
	}
}

@(private)
forward_stop :: proc(ui: ^Ui_State) {
	// send_threads have joined; decoded pixels are outside the tracked heap.
	for &p in ui.pending {forward_free(p.forward); p.forward = nil}
	delete(ui.fwd_msg); delete(ui.fwd_source)
	delete(ui.fwd_hit_rows); ui.fwd_hit_rows = {}
	session_buffer_forget(&ui.fwd_hit_keys)
	session_buffer_forget(&ui.fwd_pressed_key)
}

// Read the painted rows before layout replaces them. Their indices may no
// longer refer to the same chats after the live refresh.
@(private)
fwd_sample_pointer :: proc(ui: ^Ui_State) {
	if !ui.fwd_open {
		clear(&ui.fwd_pressed_key)
		return
	}
	pressed := mouse_pressed()
	if !pressed && !rl.IsMouseButtonReleased(.LEFT) && !forced_release {return}

	start := 0
	for row in ui.fwd_hit_rows {
		if nendo.pointer_over(nendo.id("FwdRow", u32(row.index))) {
			group := ui.fwd_hit_keys[start:row.key_end]
			if pressed {
				clear(&ui.fwd_pressed_key)
				append(&ui.fwd_pressed_key, ..group)
			} else if string(group) != string(ui.fwd_pressed_key[:]) {
				clear(&ui.fwd_pressed_key)
			}
			return
		}
		start = row.key_end
	}
	clear(&ui.fwd_pressed_key)
}

// Click/keyboard handling for the open forward picker; anything
// outside the modal dismisses it.
handle_forward :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	// A forward needs its source message to still exist; a theme share
	// carries its own payload and does not.
	stale := ui.fwd_kind == .Message && forward_source(ui) < 0
	if ui.fwd_kind == .Add_Member {
		stale = chat_peer(ui) == "" || chat_peer(ui) != ui.fwd_msg
		if !stale {stale = ui.chats[ui.selected].group_id != ui.fwd_source}
	}
	if stale || rl.IsKeyPressed(.ESCAPE) {
		ui.fwd_open = false
		ui.focus = .Compose
		return
	}
	edit_text(ui, &ui.fwd_filter)
	if field_mouse(ui, &ui.fwd_filter, "FwdFilter") {
		ui.focus = .Fwd
		return
	}
	// A poll can contain the previous release and the next press.
	if !mouse_released() || rl.IsMouseButtonDown(.LEFT) {
		return
	}
	defer clear(&ui.fwd_pressed_key)
	if group := string(ui.fwd_pressed_key[:]); group != "" {
		for &chat, i in ui.chats {
			if chat.group_id != group {continue}
			filter := strings.to_lower(string(ui.fwd_filter[:]), context.temp_allocator)
			title := strings.builder_make(context.temp_allocator)
			if !fwd_visible(ui, i, filter, &title) {break}
			ui.fwd_open = false
			ui.focus = .Compose
			if ui.fwd_kind == .Theme {
				share_theme(ui, client, i)
			} else if ui.fwd_kind == .Add_Member {
				// Use the group's own invite form and its existing admin
				// checks rather than applying member actions to the DM.
				peer := strings.clone(ui.fwd_msg)
				defer delete(peer)
				close_group_info(ui)
				select_chat(ui, client, i)
				open_group_info(ui, client, .Members)
				ed_set(ui, &ui.invite_input, peer)
			} else {
				do_forward(ui, client, i)
			}
			return
		}
	}
	if clicked("FwdClose") || !nendo.pointer_over(nendo.id("FwdModal")) {
		ui.fwd_open = false
		ui.focus = .Compose
	}
}
