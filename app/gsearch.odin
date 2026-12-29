// Global literal search over locally stored history. The request and
// result pages survive closing the modal and jumping into a chat.
package main

import "core:fmt"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

GS_RECENT_MAX :: 8
GS_HITS_MAX :: 40

Gs_Hit :: struct {
	group:   string, // stable across chat-list reorderings
	chat:    int, // index into ui.chats
	msg_id:  string,
	title:   string, // chat title
	sender:  string, // display label, "you" for own
	snippet: string, // one flattened line around the match
	at:      string, // day label + clock, as the chat dates it
	when_at: u64, // sort key, and the source for reformatting `at`
	system:  ^marmot.Group_System_Event, // worker hit awaiting its sentence; borrowed from Search_Job.pages
}

// Case fold + latin-1 diacritic strip: "É" matches "e". A tiny fold
// table; anything past latin-1 passes through lowercased, a real
// Unicode normalizer is not worth vendoring here.
gs_fold :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for r in s {
		c := unicode.to_lower(r)
		switch c {
		case 'à' ..= 'å':
			c = 'a'
		case 'ç':
			c = 'c'
		case 'è' ..= 'ë':
			c = 'e'
		case 'ì' ..= 'ï':
			c = 'i'
		case 'ñ':
			c = 'n'
		case 'ò' ..= 'ö', 'ø':
			c = 'o'
		case 'ù' ..= 'ü':
			c = 'u'
		case 'ý', 'ÿ':
			c = 'y'
		}
		strings.write_rune(&b, c)
	}
	return strings.to_string(b)
}

// Ordered subsequence: every needle rune appears in the haystack in
// order ("wnl" hits "white noise linux").
gs_subseq :: proc(hay, needle: string) -> bool {
	rest := needle
	for r in hay {
		if len(rest) == 0 {
			return true
		}
		nr, w := utf8.decode_rune_in_string(rest)
		if r == nr {
			rest = rest[w:]
		}
	}
	return len(rest) == 0
}

// One line around the match: newlines flatten to spaces, long bodies
// clip to a window starting shortly before the hit rune.
// A profile token is never cut and counts as one rune of the window:
// it renders as a short mention chip, and a cut one would not parse.
gs_snippet :: proc(body: string, match_rune: int) -> string {
	SNIP_BEFORE :: 24
	SNIP_RUNES :: 90
	start := max(match_rune - SNIP_BEFORE, 0)
	b := strings.builder_make()
	if start > 0 {
		strings.write_string(&b, "…")
	}
	i, shown := 0, 0 // runes walked, window runes written
	for at := 0; at < len(body); {
		if shown >= SNIP_RUNES {
			strings.write_string(&b, "…")
			break
		}
		if body[at] == '@' || body[at] == 'n' {
			if end, _, ok := mention_at(body, at); ok {
				i += utf8.rune_count(body[at:end])
				if i > start {
					strings.write_string(&b, body[at:end])
					shown += 1
				}
				at = end
				continue
			}
		}
		r, w := utf8.decode_rune(body[at:])
		at += w
		i += 1
		if i <= start {
			continue
		}
		strings.write_rune(&b, r == '\n' || r == '\r' ? ' ' : r)
		shown += 1
	}
	return strings.to_string(b)
}

gs_free_hit :: proc(h: Gs_Hit) {
	delete(h.group)
	delete(h.msg_id)
	delete(h.title)
	delete(h.sender)
	delete(h.snippet)
	delete(h.at)
}

gs_clear_hits :: proc(ui: ^Ui_State) {
	for h in ui.gs_hits {
		gs_free_hit(h)
	}
	clear(&ui.gs_hits)
	ui.gs_result = 0
	gs_layout_clear(&ui.gs_layout)
}

@(private)
gs_forget_chat :: proc(ui: ^Ui_State, client: ^marmot.Client, account, group: string) {
	if ui.gs_account != account {return}
	count := len(ui.gs_hits)
	#reverse for hit, i in ui.gs_hits {
		if hit.group != group {continue}
		gs_free_hit(hit)
		ordered_remove(&ui.gs_hits, i)
	}
	if len(ui.gs_hits) != count {
		ui.gs_result = 0
		gs_layout_clear(&ui.gs_layout)
	}
	#reverse for chat, i in ui.gs_chats {
		if chat.group_id != group {continue}
		append(&retired_chats, chat)
		ordered_remove(&ui.gs_chats, i)
	}
	open := ui.gs_open && ui.account_ref == account
	if ui.gs_group == group {
		gs_remove_filter(ui, 1)
		if open {
			gs_refresh(ui, client)
		} else {
			gs_reset_page(ui)
			ui.gs_resume = ui.gs_error == "" && (len(ui.gs_input) > 0 || gs_has_filters(ui))
		}
	} else if open && ui.gs_loading {
		search_request(ui, client, .Global)
	}
}

gs_check_account :: proc(ui: ^Ui_State) {
	if ui.gs_account == ui.account_ref {return}
	gs_clear_hits(ui)
	for chat in ui.gs_chats {chat_free(chat)}
	clear(&ui.gs_chats)
	ui.gs_catalog_revision = nil
	for id in ui.gs_senders {delete(id)}
	clear(&ui.gs_senders)
	ui.gs_filters_open, ui.gs_sender_explicit = false, false
	ui.gs_sender_match = .Matched
	delete(ui.gs_flash_id); ui.gs_flash_id = ""
	delete(ui.gs_flash_group); ui.gs_flash_group = ""
	ui.gs_flash_until = 0
	for text in ([]^string{&ui.gs_group, &ui.gs_sender, &ui.gs_cursor_id, &ui.gs_cursor_group, &ui.gs_error, &ui.gs_account}) {delete(text^); text^ = ""}
	for buffer in ([]^[dynamic]u8{&ui.gs_input, &ui.gs_sender_input, &ui.gs_since, &ui.gs_until}) {clear(buffer)}
	ui.gs_more, ui.gs_loading, ui.gs_append, ui.gs_resume = false, false, false, false
	ui.gs_attachment, ui.gs_picker, ui.gs_cursor_at = 0, 0, 0
	if ui.gs_jump_pending {
		jump_clear(ui)
		ui.gs_jump_pending = false
	}
	ui.gs_account = strings.clone(ui.account_ref)
}

gs_open_modal :: proc(ui: ^Ui_State, client: ^marmot.Client = nil) {
	gs_check_account(ui)
	ui.gs_open = true
	ui.focus = .GSearch
	ui.gs_picker, ui.gs_result = 0, 0
	for contact in ui.contacts {gs_add_sender(ui, contact.id_hex)}
	for member in ui.members {gs_add_sender(ui, member.id_hex)}
	if !gs_recheck_sender(ui, client) && gs_catalog_stale(ui) {ui.gs_resume = true}
}

gs_close :: proc(ui: ^Ui_State) {
	ui.gs_open = false
	ui.focus = .Compose
	ui.gs_resume = ui.gs_loading
	ui.gs_loading = false
}

// local_seconds reads larger epochs as milliseconds (from year 5138 on).
@(private = "file")
GS_YEAR_MAX :: 5000

// An unsigned decimal of `min_len` to `max_len` digits; -1 otherwise.
@(private = "file")
gs_number :: proc(text: string, min_len, max_len: int) -> int {
	if len(text) < min_len || len(text) > max_len {return -1}
	value := 0
	for c in transmute([]u8)text {
		if c < '0' || c > '9' {return -1}
		value = value * 10 + int(c - '0')
	}
	return value
}

// 1-12 for a month abbreviation in the interface language or English,
// ignoring case and a trailing period ("Okt." = "okt"); 0 otherwise.
@(private = "file")
gs_month :: proc(text: string) -> int {
	word := strings.trim_suffix(text, ".")
	for name, i in MONTH_ABBREV {
		if strings.equal_fold(word, strings.trim_suffix(tr(name), ".")) ||
		   strings.equal_fold(word, name) {
			return i + 1
		}
	}
	return 0
}

// Filter days are local calendar days, typed the way the app shows dates:
// "Oct 3", "Oct 3, 2026", "3 Oct 2026" or "2026-10-03", whatever the Date
// format setting. A missing year means this one. Returns days since the
// epoch on the local calendar.
gs_day :: proc(text: string) -> (days: i64, valid: bool) {
	parts := strings.fields_proc(
		text,
		proc(r: rune) -> bool {return r == ' ' || r == ','},
		context.temp_allocator,
	)
	year, month, day := -1, -1, -1
	switch len(parts) {
	case 1:
		iso := parts[0]
		if len(iso) != 10 || iso[4] != '-' || iso[7] != '-' {return 0, false}
		year, month, day =
			gs_number(iso[:4], 4, 4), gs_number(iso[5:7], 2, 2), gs_number(iso[8:], 2, 2)
	case 2, 3:
		year = int(local_time(now_unix()).year)
		if len(parts) == 3 {year = gs_number(parts[2], 4, 4)}
		// The month word may come before or after the day: "Oct 3", "3 Oct".
		if month = gs_month(parts[0]); month > 0 {
			day = gs_number(parts[1], 1, 2)
		} else if month = gs_month(parts[1]); month > 0 {
			day = gs_number(parts[0], 1, 2)
		}
	case:
		return 0, false
	}
	if year < 1970 || year > GS_YEAR_MAX || month < 1 || month > 12 {return 0, false}
	leap := year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
	months := [12]int{31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31}
	if leap {months[1] = 29}
	if day < 1 || day > months[month - 1] {return 0, false}
	previous := year - 1
	count := 365 * (year - 1970) + previous / 4 - previous / 100 + previous / 400 - 477
	for i in 0 ..< month - 1 {count += months[i]}
	count += day - 1
	return i64(count), true
}

// The instant a local calendar day starts. local_seconds maps an instant
// to wall-clock seconds; two fixed-point steps invert it across an offset
// change between the guess and the answer.
@(private = "file")
gs_day_start :: proc(days: i64) -> u64 {
	wall := days * 86400
	at := wall
	for _ in 0 ..< 2 {
		at = max(at, 0)
		at = wall - (i64(local_seconds(u64(at))) - at)
	}
	return u64(max(at, 0))
}

// A sample date in the user's Date format, for placeholders and errors.
@(private = "file")
gs_date_example :: proc() -> string {
	return date_text({year = 2026, month = 6, day = 12}, .Show, context.temp_allocator)
}

// The end day includes all its seconds: until is the next day's start.
gs_dates :: proc(ui: ^Ui_State) -> (since, until: u64, valid: bool) {
	valid = true
	if len(ui.gs_since) > 0 {
		days: i64
		days, valid = gs_day(string(ui.gs_since[:]))
		if !valid {return}
		since = gs_day_start(days)
	}
	if len(ui.gs_until) > 0 {
		days: i64
		days, valid = gs_day(string(ui.gs_until[:]))
		if !valid {return}
		until = gs_day_start(days + 1)
	}
	if len(ui.gs_since) > 0 && len(ui.gs_until) > 0 && since >= until {valid = false}
	return
}

gs_has_filters :: proc(ui: ^Ui_State) -> bool {
	return(
		ui.gs_group != "" ||
		ui.gs_sender != "" ||
		len(ui.gs_sender_input) > 0 ||
		len(ui.gs_since) > 0 ||
		len(ui.gs_until) > 0 ||
		ui.gs_attachment != 0 \
	)
}

@(private)
gs_add_sender :: proc(ui: ^Ui_State, key: string) {
	if key == "" || key == "you" || key == ui.account_ref {return}
	for id in ui.gs_senders {if id == key {return}}
	append(&ui.gs_senders, strings.clone(key))
}

@(private)
gs_sender_label :: proc(ui: ^Ui_State, key: string) -> string {
	if key == ui.account_ref {return tr("You")}
	for contact in ui.contacts {if contact.id_hex == key {return contact_label(ui, contact)}}
	for member in ui.members {if member.id_hex == key && member.name != "" {return member.name}}
	return sender_label(key)
}

@(private)
Gs_Sender_Match :: enum {
	Matched,
	Public_Key,
	Unmatched,
	Ambiguous,
}

@(private)
gs_sender_key :: proc(ui: ^Ui_State) -> (key: string, match: Gs_Sender_Match) {
	if ui.gs_sender_explicit {return ui.gs_sender, .Matched}
	text := strings.trim_space(string(ui.gs_sender_input[:]))
	if text == "" {return "", .Matched}
	if key := deeplink_hex(text); key != "" {
		return strings.to_lower(key, context.temp_allocator), .Public_Key
	}
	if ui.account_ref != "" {
		if strings.equal_fold(text, tr("You")) {return ui.account_ref, .Matched}
		cached := profile_cached(ui.account_ref)
		own := cached.name_at == {} ? ui.profile.name : cached.name
		if own == "" {own = alias_of(ui.account_ref)}
		if strings.equal_fold(text, strings.trim_space(own)) {key = ui.account_ref}
	}
	for id in ui.gs_senders {
		if strings.equal_fold(text, gs_sender_label(ui, id)) ||
		   strings.equal_fold(text, sender_label(id)) {
			if key != "" && key != id {return "", .Ambiguous}
			key = id
		}
	}
	for contact in ui.contacts {
		if strings.equal_fold(text, contact_label(ui, contact)) ||
		   strings.equal_fold(text, contact.name) ||
		   text == contact.npub {
			if key != "" && key != contact.id_hex {return "", .Ambiguous}
			key = contact.id_hex
		}
	}
	for member in ui.members {
		if strings.equal_fold(text, member.name) || text == member.npub {
			if key != "" && key != member.id_hex {return "", .Ambiguous}
			key = member.id_hex
		}
	}
	return key, key == "" ? .Unmatched : .Matched
}

gs_remove_filter :: proc(ui: ^Ui_State, index: u32) {
	switch index {
	case 0:
		clear(&ui.gs_input)
	case 1:
		delete(ui.gs_group); ui.gs_group = ""
	case 2:
		ui.gs_sender_explicit = false
		delete(ui.gs_sender); ui.gs_sender = ""; clear(&ui.gs_sender_input)
	case 3:
		clear(&ui.gs_since)
	case 4:
		clear(&ui.gs_until)
	case 5:
		ui.gs_attachment = 0
	}
}

@(private = "file")
gs_reset_page :: proc(ui: ^Ui_State) {
	ui.gs_more, ui.gs_append = false, false
	ui.gs_cursor_at = 0
	delete(ui.gs_cursor_id); ui.gs_cursor_id = ""
	delete(ui.gs_cursor_group); ui.gs_cursor_group = ""
}

@(private = "file")
gs_update_sender :: proc(ui: ^Ui_State) -> bool {
	key, match := gs_sender_key(ui)
	if match == .Public_Key {
		ed_set(ui, &ui.gs_sender_input, gs_sender_label(ui, key))
		ui.gs_sender_explicit = true
		match = .Matched
	}
	if key != ui.gs_sender {
		sender := strings.clone(key)
		delete(ui.gs_sender); ui.gs_sender = sender
	} else if match == ui.gs_sender_match {
		return false
	}
	ui.gs_sender_match = match
	return true
}

gs_refresh :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	gs_check_account(ui)
	gs_update_sender(ui)
	gs_refresh_results(ui, client)
}

@(private)
gs_recheck_sender :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if !ui.gs_open ||
	   ui.gs_sender_explicit ||
	   len(ui.gs_sender_input) == 0 ||
	   !gs_update_sender(ui) {return false}
	gs_refresh_results(ui, client)
	return true
}

@(private = "file")
gs_refresh_results :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	gs_clear_hits(ui)
	gs_reset_page(ui)
	ui.gs_resume = false
	delete(ui.gs_error); ui.gs_error = ""
	ui.gs_loading = false
	switch ui.gs_sender_match {
	case .Unmatched:
		ui.gs_error = strings.clone(
			tr(
				"Couldn't find a sender with that name. Check the name or choose from Known senders.",
			),
		)
	case .Ambiguous:
		ui.gs_error = strings.clone(
			tr("Several senders have that name. Choose a person from Known senders."),
		)
	case .Matched, .Public_Key:
		if _, _, valid := gs_dates(ui); !valid {
			ui.gs_error = fmt.aprintf(
				tr("Enter dates like %s, with the start on or before the end."),
				gs_date_example(),
			)
		}
	}
	if ui.gs_error == "" && (len(ui.gs_input) != 0 || gs_has_filters(ui)) {
		search_request(ui, client, .Global)
	} else if gs_catalog_stale(ui) {
		search_request(ui, client, .Global, catalog_only = true)
	}
}

@(private)
gs_notes_updated :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	search_revision += 1
	#reverse for chat, i in ui.gs_chats {
		if notes_destination(ui, chat.group_id) == chat.group_id {continue}
		append(&retired_chats, chat)
		ordered_remove(&ui.gs_chats, i)
	}
	if ui.gs_open && client != nil {
		gs_refresh(ui, client)
	} else if ui.gs_account == ui.account_ref {
		gs_clear_hits(ui)
		gs_reset_page(ui)
		ui.gs_resume = len(ui.gs_input) > 0 || gs_has_filters(ui)
	}
}

gs_next :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.gs_loading || !ui.gs_more || ui.gs_error != "" {return}
	ui.gs_append, ui.gs_loading = true, true
	search_request(ui, client, .Global)
}

// Push the current query to the front of the persisted recents.
gs_remember :: proc(ui: ^Ui_State) {
	q := strings.trim_space(string(ui.gs_input[:]))
	if len(q) == 0 {
		return
	}
	for recent, i in ui.prefs.recent_searches {
		if recent == q {
			delete(recent)
			ordered_remove(&ui.prefs.recent_searches, i)
			break
		}
	}
	inject_at(&ui.prefs.recent_searches, 0, strings.clone(q))
	for len(ui.prefs.recent_searches) > GS_RECENT_MAX {
		delete(pop(&ui.prefs.recent_searches))
	}
	save_settings(ui)
}

// Select the hit's chat and hand the message id to the frame loop,
// which centers the row once the new timeline has laid out.
gs_jump :: proc(ui: ^Ui_State, client: ^marmot.Client, group, msg_id: string) {
	if notes_unverified(ui, group) {return}
	source := notes_have_group(ui, group) ? strings.clone(group) : ""
	group := notes_destination(ui, group)
	id := strings.clone(msg_id)
	gs_close(ui)
	chat_index := -1
	for chat, i in ui.chats {if chat.group_id == group {chat_index = i; break}}
	if chat_index < 0 {
		gs_keep_open_chat(ui, group)
		for chat, i in ui.chats {if chat.group_id == group {chat_index = i; break}}
	}
	if chat_index < 0 {
		delete(id)
		delete(source)
		return
	}
	select_chat(ui, client, chat_index)
	ui.page = .Chats
	jump_clear(ui)
	ui.jump_id, ui.jump_group = id, source
	ui.reading_pending = {}
	ui.gs_jump_pending = true
	ui.scroll_pending = false
}

// Called before the frame loop consumes jump_id. Keep paging the existing
// timeline subscription until an older search result is in the layout.
gs_seek_jump :: proc(ui: ^Ui_State) -> bool {
	if !ui.gs_jump_pending {return false}
	for msg in ui.messages {
		if msg.id == ui.jump_id && (ui.jump_group == "" || msg.group == ui.jump_group) {
			if thread_cur(ui) != msg.thread_of ||
			   (msg.thread_of != "" && thread_source(ui) != msg.group) {
				thread_clear(ui)
				if msg.thread_of != "" {thread_push(ui, msg.thread_of, msg.group)}
				ui.scroll_pending = false
				return true // the next layout must render the selected thread
			}
			gs_flash_jump(ui, msg.id, msg.group)
			ui.gs_jump_pending = false
			return false
		}
	}
	if !ui.tl_has_more && ui.timeline_error == "" && ui.jump_id != "" {
		pin := ui.prefs.message_pins[pin_chat_key(ui)]
		if pin.id == ui.jump_id && pin.group == ui.jump_group {ui.exhausted_pin = pin}
	}
	if ui.jump_id == "" || !ui.tl_has_more || ui.timeline_error != "" || timeline_job == nil {
		ui.gs_jump_pending = false
		return false
	}
	timeline_paginate(ui, .Older, preserve_anchor = true)
	return true
}

GS_ATTACHMENT_LABELS := [6]string {
	N_("Any type"),
	N_("Images"),
	N_("Videos"),
	N_("Audio"),
	N_("Files"),
	N_("Any attachment"),
}

@(private)
gs_flash_jump :: proc(ui: ^Ui_State, id: string, group := "") {
	id, group := strings.clone(id), strings.clone(group)
	delete(ui.gs_flash_id); delete(ui.gs_flash_group)
	ui.gs_flash_id, ui.gs_flash_group = id, group
	ui.gs_flash_until = rl.GetTime() + 2.5
}

@(private)
gs_jump_glow :: proc(id: string, group := "") -> f32 {
	if g_ui == nil ||
	   id == "" ||
	   id != g_ui.gs_flash_id ||
	   (g_ui.gs_flash_group != "" && group != g_ui.gs_flash_group) {return 0}
	left := g_ui.gs_flash_until - rl.GetTime()
	if left <= 0 {return 0}
	anim_moving += 1
	return min(1, f32(left))
}

// An archived destination is navigation state, not an unarchive operation.
gs_keep_open_chat :: proc(ui: ^Ui_State, group: string) {
	if group == "" {return}
	if notes_unverified(ui, group) {return}
	for chat in ui.chats {if chat.group_id == group {return}}
	if group == ui.notes_archive.group_id {
		copy := chat_clone(ui.notes_archive)
		copy.search_only = true
		append(&ui.chats, copy)
		return
	}
	for source in ([][]Chat_Row_Ui{ui.gs_chats[:], ui.archived[:]}) {
		for chat in source {
			if chat.group_id != group {continue}
			copy := chat_clone(chat)
			copy.search_only = true
			append(&ui.chats, copy)
			return
		}
	}
}

gs_chat_choices :: proc(ui: ^Ui_State) -> []Chat_Row_Ui {
	return len(ui.gs_chats) > 0 ? ui.gs_chats[:] : ui.chats[:]
}

gs_chat_label :: proc(ui: ^Ui_State) -> string {
	if ui.gs_group == "" {return tr("All chats")}
	group := notes_destination(ui, ui.gs_group)
	for chat in gs_chat_choices(ui) {if chat.group_id == group {return chat.title}}
	return ui.gs_group
}

gs_filter_button :: proc(id, label: string, active: bool) {
	if nendo.box(nendo.id(id))(
	{
		width = nendo.grow(),
		height = nendo.fixed(tap_size() ? tap_min() : 30),
		padding = {left = 10, right = 10},
		gap = 6,
		align = {y = .Center},
		color = active ? SELECTED : hovered() ? HOVER : ROW_BG,
		radius = rr(6),
		border = {color = active ? ACCENT : FIELD_BORDER, width = bw()},
	},
	) {
		if nendo.box(nendo.id_local("GsFilterLabel"))({width = nendo.grow(), clip = {x = true}}) {
			nendo.text(label, {font = FONT_BODY, size = 12, color = TEXT, wrap = .None})
		}
		nendo.text("⌄", {font = FONT_BODY, size = 12, color = TEXT_DIM})
		if hovered() {cursor_raise(.Pointer)}
	}
}

gs_chip :: proc(index: u32, label: string, width: f32) {
	if nendo.box(nendo.id("GsChip", index))(
	{
		width = nendo.fixed(width),
		height = nendo.fixed(tap_size() ? tap_min() : 26),
		padding = {left = 8, right = 8},
		gap = 6,
		align = {y = .Center},
		color = SELECTED,
		radius = rr(13),
	},
	) {
		if nendo.box(nendo.id_local("GsChipLabel"))({width = nendo.grow(), clip = {x = true}}) {
			nendo.text(label, {font = FONT_BODY, size = 11, color = TEXT, wrap = .None})
		}
		nendo.text(ICON_CLOSE, {font = FONT_ICON, size = 9, color = ACCENT})
		if hovered() {tooltip(label); cursor_raise(.Pointer)}
	}
}

gs_option :: proc(ui: ^Ui_State, index: int) -> (label, key: string) {
	switch ui.gs_picker {
	case 1:
		if index == 0 {return tr("All chats"), ""}
		chats := gs_chat_choices(ui)
		return chats[index - 1].title, chats[index - 1].group_id
	case 2:
		if index == 0 {return tr("Any sender"), ""}
		if index == 1 {return tr("You"), ui.account_ref}
		id := ui.gs_senders[index - 2]
		return gs_sender_label(ui, id), id
	case 3:
		return tr(GS_ATTACHMENT_LABELS[index]), ""
	}
	return
}

gs_filter_options :: proc(ui: ^Ui_State) {
	if ui.gs_picker == 0 {return}
	row_height := tap_size() ? tap_min() : 32
	count :=
		ui.gs_picker == 1 ? len(gs_chat_choices(ui)) + 1 : ui.gs_picker == 2 ? len(ui.gs_senders) + 2 : 6
	if nendo.box(nendo.id("GsOptions"))(
	{
		width = nendo.fixed(min(420, modal_w(nendo.id("GsModal"), 560) - 40)),
		height = nendo.fixed(min(modal_h(264), f32(min(count, 6)) * row_height)),
		direction = .Column,
		color = CARD,
		border = {color = CARD_BORDER, width = bw()},
		radius = rr(8),
		clip = {y = true, scroll = true},
		floating = {
			attach_to = .Element,
			parent = nendo.id(ui.gs_picker == 1 ? "GsChat" : ui.gs_picker == 2 ? "GsSender" : "GsAttachment").id,
			z = 15,
			offset = {0, 4},
			attach = {
				element = ui.gs_picker == 3 ? .Right_Top : .Left_Top,
				parent = ui.gs_picker == 3 ? .Right_Bottom : .Left_Bottom,
			},
		},
	},
	) {
		rows := nendo.virtual_rows(nendo.id("GsOptionRows"), count, row_height)
		for i in rows.first ..< rows.end {
			label, key := gs_option(ui, i)
			selected :=
				ui.gs_picker == 1 ? ui.gs_group == key : ui.gs_picker == 2 ? ui.gs_sender == key : int(ui.gs_attachment) == i
			if nendo.box(nendo.id("GsOption", u32(i)))(
			{
				width = nendo.grow(),
				height = nendo.fixed(f32(row_height)),
				padding = {left = 10, right = 10},
				gap = 8,
				align = {y = .Center},
				color = hovered() ? HOVER : {},
				clip = {x = true},
			},
			) {
				nendo.text(
					selected ? ICON_CHECK : " ",
					{font = FONT_ICON, size = 10, color = ACCENT},
				)
				if nendo.box(nendo.id_local("GsOptionLabel"))(
				{width = nendo.grow(), clip = {x = true}},
				) {
					nendo.text(label, {font = FONT_BODY, size = 12, color = TEXT, wrap = .None})
				}
				if ui.gs_picker == 2 && i > 1 && ui.gs_sender_match == .Ambiguous {
					nendo.text(short_hex(key), {font = FONT_MONO, size = 10, color = TEXT_LO})
				}
				if hovered() {cursor_raise(.Pointer)}
			}
		}
	}
	scrollbar(nendo.id("GsOptions"), 16)
}

@(private)
gs_field :: proc(ui: ^Ui_State, id: string, buf: ^[dynamic]u8, hint: string, focus: Focus) {
	if nendo.box(nendo.id(id))(
	{
		width = nendo.grow(),
		height = nendo.fixed(tap_size() ? tap_min() : 36),
		padding = {left = 12, right = 12},
		align = {y = .Center},
		color = ROW_BG,
		radius = rr(8),
		border = {color = ui.focus == focus ? ACCENT : FIELD_BORDER, width = bw()},
		clip = {x = true},
	},
	) {
		field_text(ui, id, buf, hint, ui.focus == focus, 13, TEXT_LO)
	}
}

gsearch_modal :: proc(ui: ^Ui_State) {
	sender_valid := ui.gs_sender_match == .Matched
	_, _, dates_valid := gs_dates(ui)
	modal_width := modal_w(nendo.id("GsModal"), 560)
	if nendo.box(nendo.id("GsModal"))(
	{
		width = nendo.fixed(modal_width),
		height = nendo.fixed(modal_h(660)),
		direction = .Column,
		padding = nendo.pad(GS_MODAL_PAD),
		gap = 8,
		color = CARD,
		radius = rr(16),
		border = {color = CARD_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			z = 13,
			offset = {0, rise(nendo.id("GsModal"))},
			attach = {element = .Center_Center, parent = .Center_Center},
		},
	},
	) {
		if nendo.box(nendo.id("GsHead"))({width = nendo.grow(), align = {y = .Center}}) {
			nendo.text(tr("Search all chats"), {font = FONT_TITLE, size = 20, color = TEXT})
			if nendo.box(nendo.id("GsHeadGap"))({width = nendo.grow()}) {}
			if nendo.box(nendo.id("GsClose"))(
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

		if nendo.box(nendo.id("GsNotice"))({width = nendo.grow(), direction = .Column}) {
			// Keep the wrapped notice's height while progress takes its place.
			nendo.text(
				tr(
					"Searches only history stored on this device. Older or unsynced messages may be missing.",
				),
				{font = FONT_BODY, size = 11, color = ui.gs_loading ? {} : TEXT_LO},
			)
			if ui.gs_loading {
				if nendo.box(nendo.id("GsProgress"))(
				{
					width = nendo.percent(1),
					direction = .Column,
					gap = 2,
					floating = {attach_to = .Parent, pointer = .Passthrough},
				},
				) {
					nendo.text(
						tr("Searching local history…"),
						{font = FONT_BODY, size = 11, color = TEXT_DIM},
					)
					busy_bar("GsBusy", modal_width - 2 * GS_MODAL_PAD)
				}
			}
		}
		if nendo.box(nendo.id("GsBody"))(
		{
			width = nendo.grow(),
			height = nendo.grow(),
			direction = .Column,
			gap = 8,
			padding = {right = GS_BODY_PAD},
			clip = {y = true, scroll = true},
		},
		) {
			if nendo.box(nendo.id("GsInput"))(
			{
				width = nendo.grow(),
				height = nendo.fixed(tap_size() ? tap_min() : 36),
				padding = {left = 12, right = 12},
				gap = 8,
				align = {y = .Center},
				color = ROW_BG,
				radius = rr(8),
				border = {color = ui.focus == .GSearch ? ACCENT : FIELD_BORDER, width = bw()},
			},
			) {
				nendo.text(ICON_SEARCH, {font = FONT_ICON, size = 12, color = TEXT_LO})
				field_text(
					ui,
					"GsInput",
					&ui.gs_input,
					tr("Search messages"),
					ui.focus == .GSearch,
					13,
					TEXT_LO,
				)
			}

			if single_pane() {
				gs_filter_button(
					"GsFiltersToggle",
					tr("Filters"),
					ui.gs_filters_open || gs_has_filters(ui),
				)
			}
			if !single_pane() || ui.gs_filters_open {
				if nendo.box(nendo.id("GsFilters"))({width = nendo.grow(), gap = 8}) {
					gs_filter_button("GsChat", gs_chat_label(ui), ui.gs_group != "")
					gs_filter_button(
						"GsAttachment",
						tr(GS_ATTACHMENT_LABELS[ui.gs_attachment]),
						ui.gs_attachment != 0,
					)
				}
				if nendo.box(nendo.id("GsSenderRow"))(
				{width = nendo.grow(), direction = single_pane() ? .Column : .Row, gap = 8},
				) {
					gs_field(
						ui,
						"GsSenderInput",
						&ui.gs_sender_input,
						tr("Sender name or public key"),
						.GSearch_Sender,
					)
					if nendo.box(nendo.id("GsKnownSenderBox"))({width = nendo.fixed(120)}) {
						gs_filter_button("GsSender", tr("Known senders"), ui.gs_picker == 2)
					}
				}
				if !sender_valid && ui.gs_error != "" {
					nendo.text(ui.gs_error, {font = FONT_BODY, size = 12, color = DANGER})
				}
				if nendo.box(nendo.id("GsDates"))(
				{width = nendo.grow(), direction = single_pane() ? .Column : .Row, gap = 8},
				) {
					if nendo.box(nendo.id("GsStartCol"))(
					{width = nendo.grow(), direction = .Column, gap = 3},
					) {
						nendo.text(
							tr("Start day"),
							{font = FONT_BODY, size = 11, color = TEXT_DIM},
						)
						gs_field(ui, "GsSince", &ui.gs_since, tr("Any day"), .GSearch_Since)
					}
					if nendo.box(nendo.id("GsEndCol"))(
					{width = nendo.grow(), direction = .Column, gap = 3},
					) {
						nendo.text(
							tr("End day (inclusive)"),
							{font = FONT_BODY, size = 11, color = TEXT_DIM},
						)
						gs_field(ui, "GsUntil", &ui.gs_until, tr("Any day"), .GSearch_Until)
					}
				}
				if !dates_valid && sender_valid && ui.gs_error != "" {
					nendo.text(ui.gs_error, {font = FONT_BODY, size = 12, color = DANGER})
				}
			}
			if single_pane() && !ui.gs_filters_open {
				labels: [6]string
				if ui.gs_group != "" {labels[1] = fmt.tprintf(tr("Chat: %s"), gs_chat_label(ui))}
				if len(ui.gs_sender_input) >
				   0 {labels[2] = fmt.tprintf(tr("Sender: %s"), string(ui.gs_sender_input[:]))}
				if len(ui.gs_since) >
				   0 {labels[3] = fmt.tprintf(tr("From: %s"), string(ui.gs_since[:]))}
				if len(ui.gs_until) >
				   0 {labels[4] = fmt.tprintf(tr("Through: %s"), string(ui.gs_until[:]))}
				if ui.gs_attachment != 0 {labels[5] = tr(GS_ATTACHMENT_LABELS[ui.gs_attachment])}
				avail := modal_width - 2 * GS_MODAL_PAD - GS_BODY_PAD
				at := 1
				for at < len(labels) {
					if labels[at] == "" {at += 1; continue}
					if nendo.box(nendo.id("GsChips", u32(at)))({width = nendo.grow(), gap = 6}) {
						used: f32
						for at < len(labels) {
							if labels[at] == "" {at += 1; continue}
							width := min(
								avail,
								rl.MeasureTextLine(FONT_BODY, 11, labels[at], 0).x + 32,
							)
							if used > 0 && used + width > avail {break}
							gs_chip(u32(at), labels[at], width)
							used += width + 6
							at += 1
						}
					}
				}
			}
			if single_pane() &&
			   !ui.gs_filters_open &&
			   ui.gs_error != "" &&
			   (!sender_valid || !dates_valid) {
				nendo.text(ui.gs_error, {font = FONT_BODY, size = 12, color = DANGER})
			}
			if !ui.gs_loading && ui.gs_error != "" && sender_valid && dates_valid {
				nendo.text(ui.gs_error, {font = FONT_BODY, size = 12, color = DANGER})
				settings_button("GsRetry", tr("Search again"))
			}

			empty := len(ui.gs_input) == 0 && !gs_has_filters(ui)
			if empty && len(ui.prefs.recent_searches) > 0 {
				if nendo.box(nendo.id("GsRecentHead"))({padding = {left = 4, top = 2}}) {
					nendo.text(
						tr("RECENT"),
						{font = FONT_MONO, size = 11, color = TEXT_LO, spacing = 2},
					)
				}
				for q, i in ui.prefs.recent_searches {
					if nendo.box(nendo.id("GsRecent", u32(i)))(
					{
						width = nendo.grow(),
						padding = {left = 10, right = 10, top = 8, bottom = 8},
						gap = 10,
						align = {y = .Center},
						color = hovered() ? HOVER : {},
						radius = rr(8),
					},
					) {
						nendo.text(ICON_SEARCH, {font = FONT_ICON, size = 11, color = TEXT_LO})
						nendo.text(q, {font = FONT_BODY, size = 13, color = TEXT})
					}
				}
			} else if empty {
				nendo.text(
					tr("Type to search all chats."),
					{font = FONT_BODY, size = 13, color = TEXT_DIM},
				)
			} else if !ui.gs_loading && ui.gs_error == "" && len(ui.gs_hits) == 0 {
				nendo.text(tr("No matches."), {font = FONT_BODY, size = 13, color = TEXT_DIM})
			}

			gs_results(ui, modal_width)
			if ui.gs_more && ui.gs_error == "" {
				state: Settings_Control_State = ui.gs_loading ? .Disabled : .Enabled
				settings_button("GsMore", tr("More results"), state = state)
			}
		}
		scrollbar(nendo.id("GsBody"), 14)
		gs_filter_options(ui)
	}
}

// Input while the modal is open; anything outside dismisses it.
handle_gsearch :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if rl.IsKeyPressed(.ESCAPE) && !rl.ImeKeyOwned(.ESCAPE) {
		if ui.gs_picker != 0 {ui.gs_picker = 0} else {gs_close(ui)}
		return
	}
	if ui.gs_resume {
		ui.gs_resume = false
		if ui.gs_error == "" || gs_catalog_stale(ui) {
			search_request(ui, client, .Global, catalog_only = ui.gs_error != "")
		}
	}
	if ui.gs_picker != 0 {
		if mouse_released() {
			count :=
				ui.gs_picker == 1 ? len(gs_chat_choices(ui)) + 1 : ui.gs_picker == 2 ? len(ui.gs_senders) + 2 : 6
			for i in 0 ..< count {
				if !nendo.pointer_over(nendo.id("GsOption", u32(i))) {continue}
				label, key := gs_option(ui, i)
				switch ui.gs_picker {
				case 1:
					delete(ui.gs_group); ui.gs_group = strings.clone(key)
				case 2:
					delete(ui.gs_sender); ui.gs_sender = strings.clone(key)
					ui.gs_sender_explicit = key != ""
					ed_set(ui, &ui.gs_sender_input, i == 0 ? "" : label)
				case 3:
					ui.gs_attachment = u32(i)
				}
				ui.gs_picker = 0
				gs_refresh(ui, client)
				return
			}
			ui.gs_picker = 0
		}
		return // floating options must not click or type into fields below
	}

	pasted := false
	if field_mouse(
		ui,
		&ui.gs_input,
		"GsInput",
	) {ui.focus = .GSearch; pasted = rl.IsMouseButtonPressed(.MIDDLE)}
	if field_mouse(
		ui,
		&ui.gs_sender_input,
		"GsSenderInput",
		13,
	) {ui.focus = .GSearch_Sender; pasted = rl.IsMouseButtonPressed(.MIDDLE)}
	if field_mouse(
		ui,
		&ui.gs_since,
		"GsSince",
		13,
	) {ui.focus = .GSearch_Since; pasted = rl.IsMouseButtonPressed(.MIDDLE)}
	if field_mouse(
		ui,
		&ui.gs_until,
		"GsUntil",
		13,
	) {ui.focus = .GSearch_Until; pasted = rl.IsMouseButtonPressed(.MIDDLE)}
	fields := [?]Focus{.GSearch, .GSearch_Sender, .GSearch_Since, .GSearch_Until}
	boxes := [?]string{"GsInput", "GsSenderInput", "GsSince", "GsUntil"}
	if !rl.ImeKeyOwned(.TAB) {
		if at, moved := tab_focus(fields[:], &ui.focus); moved {
			scroll_into_view(nendo.id("GsBody"), nendo.id(boxes[at]))
		}
	}
	buf: ^[dynamic]u8
	#partial switch ui.focus {
	case .GSearch:
		buf = &ui.gs_input
	case .GSearch_Sender:
		buf = &ui.gs_sender_input
	case .GSearch_Since:
		buf = &ui.gs_since
	case .GSearch_Until:
		buf = &ui.gs_until
	}
	changed := false
	if buf != nil {
		before := strings.clone(string(buf[:]), context.temp_allocator)
		typed := edit_text(ui, buf)
		changed = pasted || typed >= 0 || string(buf[:]) != before
		if changed {
			if buf == &ui.gs_sender_input {ui.gs_sender_explicit = false}
			gs_refresh(ui, client)
		}
	}
	enter := !rl.ImeKeyOwned(.ENTER) && rl.IsKeyPressed(.ENTER)
	if enter && !changed {
		#partial switch ui.focus {
		case .GSearch_Sender:
			ui.focus = .GSearch_Since
		case .GSearch_Since:
			ui.focus = .GSearch_Until
		case .GSearch_Until:
			ui.focus = .GSearch
		case .GSearch:
			if ui.gs_error == "" && len(ui.gs_hits) > 0 {
				at := max(ui.gs_result - 1, 0)
				if ui.gs_result != 0 && !gs_result_visible(at) {
					gs_reveal_result(ui)
					return
				}
				hit := &ui.gs_hits[at]
				gs_remember(ui)
				gs_jump(ui, client, hit.group, hit.msg_id)
				return
			}
		}
	}

	if !mouse_released() {
		if !enter && !changed && ui.focus == .GSearch && ui.gs_error == "" && len(ui.gs_hits) > 0 {
			down := rl.IsPlainKeyPressed(.DOWN, repeat = true) && !rl.ImeKeyOwned(.DOWN)
			up := rl.IsPlainKeyPressed(.UP, repeat = true) && !rl.ImeKeyOwned(.UP)
			if down != up {
				if ui.gs_result == 0 {
					ui.gs_result = down ? 1 : len(ui.gs_hits)
				} else {
					ui.gs_result = clamp(ui.gs_result + int(down) - int(up), 1, len(ui.gs_hits))
				}
				gs_reveal_result(ui)
			}
		}
		return
	}
	for i in 0 ..< 6 {
		if nendo.pointer_over(nendo.id("GsChip", u32(i))) {
			gs_remove_filter(ui, u32(i))
			gs_refresh(ui, client)
			return
		}
	}
	if clicked(
		"GsFiltersToggle",
	) {ui.gs_filters_open = !ui.gs_filters_open; ui.focus = .GSearch; return}
	if clicked("GsChat") {ui.gs_picker = 1; return}
	if clicked("GsSender") {ui.gs_picker = 2; return}
	if clicked("GsAttachment") {ui.gs_picker = 3; return}
	if clicked("GsMore") {gs_next(ui, client); return}
	if clicked("GsRetry") {gs_refresh(ui, client); return}
	if len(ui.gs_input) == 0 && !gs_has_filters(ui) {
		for q, i in ui.prefs.recent_searches {
			if nendo.pointer_over(nendo.id("GsRecent", u32(i))) {
				ed_set(ui, &ui.gs_input, q)
				ui.focus = .GSearch
				gs_refresh(ui, client)
				return
			}
		}
	}
	for hit, i in ui.gs_hits {
		if nendo.pointer_over(nendo.id("GsHit", u32(i))) {
			gs_remember(ui)
			gs_jump(ui, client, hit.group, hit.msg_id)
			return
		}
	}
	if clicked("GsClose") || !nendo.pointer_over(nendo.id("GsModal")) {
		gs_close(ui)
	}
}
