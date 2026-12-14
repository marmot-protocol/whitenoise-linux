// Composer :shortcode: autocomplete, the emoji twin of @-mentions:
// typing ":smi" after whitespace pops a list of emoji whose shortcode
// matches; Enter or a click replaces the ":token" with the emoji.
//
//   "lol :joy"  --Enter-->  "lol 😂 "
//   "hi :part"  --Enter-->  "hi :party: "   (custom, ships as NIP-30)
package main

import "core:fmt"
import "core:strings"
import "core:text/edit"

import "nendo"
import rl "sdlrl"

SHORTCODE_CANDS_MAX :: 8

// Two characters before the popover opens, so "a :)" or a lone ":"
// in prose stays quiet.
SHORTCODE_QUERY_MIN :: 2

// One popover row. Strings slice long-lived storage (the catalog,
// custom_emoji_names, BUILTIN_EMOJI), so the list survives the
// popover's close animation.
Shortcode_Cand :: struct {
	emoji: string, // catalog emoji to insert; "" = custom shortcode
	code:  string, // shortcode without colons, "joy"
}

// Shortcode alphabet: the catalog's aliases use [a-z0-9_+-] (":+1:",
// ":t-rex:"), custom codes the same minus '+'.
@(private = "file")
query_ok :: proc(query: string) -> bool {
	for c in transmute([]u8)query {
		alnum := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if !alnum && c != '_' && c != '-' && c != '+' {
			return false
		}
	}
	return true
}

// 0 = exact, 1 = prefix, 2 = substring, -1 = no hit.
SHORTCODE_TIERS :: 3

@(private = "file")
code_rank :: proc(code, q: string) -> int {
	if code == q {
		return 0
	}
	if strings.has_prefix(code, q) {
		return 1
	}
	if strings.contains(code, q) {
		return 2
	}
	return -1
}

// Best-ranked alias of a catalog row, whose search name carries its
// aliases colon-wrapped: "grinning squinting face :laughing: laughing
// :satisfied: satisfied".
@(private = "file")
catalog_alias :: proc(name, q: string) -> (alias: string, rank: int) {
	rank = -1
	rest := name
	for word in strings.fields_iterator(&rest) {
		if len(word) < 3 || word[0] != ':' || word[len(word) - 1] != ':' {
			continue
		}
		code := word[1:len(word) - 1]
		r := code_rank(code, q)
		if r >= 0 && (rank < 0 || r < rank) {
			alias, rank = code, r
		}
	}
	return
}

@(private)
quick_react_draft :: proc(ui: ^Ui_State) -> bool {
	return(
		ui.editing == "" &&
		strings.has_prefix(strings.trim_left_space(string(ui.compose[:])), "+:") \
	)
}

@(private)
quick_react_clear :: proc(ui: ^Ui_State) {
	if id, armed := ui.quick_react_target.?; armed {delete(id)}
	delete(ui.quick_react_target_group)
	ui.quick_react_target_group = ""
	ui.quick_react_target = nil
}

@(private)
quick_react_pin :: proc(ui: ^Ui_State, id: string, group := "") {
	if old, armed := ui.quick_react_target.?;
	   armed && old == id && ui.quick_react_target_group == group {return}
	quick_react_clear(ui)
	ui.quick_react_target = strings.clone(id)
	ui.quick_react_target_group = strings.clone(group)
}

@(private)
quick_react_sync :: proc(ui: ^Ui_State) {
	if !quick_react_draft(ui) {
		quick_react_clear(ui)
	} else if ui.quick_react_target == nil {
		if ui.replying != "" {
			quick_react_pin(ui, ui.replying, ui.replying_group)
		} else {
			quick_react_pin(ui, ui.quick_react_visible, ui.quick_react_visible_group)
		}
	}
}

@(private)
quick_react_new_route :: proc(ui: ^Ui_State) {
	// A restored draft or a thread change has no implicit target in the new view.
	if quick_react_draft(ui) {quick_react_pin(ui, "")} else {quick_react_clear(ui)}
}

@(private)
quick_react_eligible :: proc(ui: ^Ui_State, msg: ^Msg_Ui) -> bool {
	return(
		!(ui.selected >= 0 &&
			ui.selected < len(ui.chats) &&
			chat_holds_media(ui.chats[ui.selected])) &&
		msg.id != "" &&
		!msg.deleted &&
		!msg.system &&
		!msg.unsupported &&
		!message_group_reinitialized(ui, msg.group) &&
		msg.delivery != .PENDING &&
		msg.delivery != .FAILED &&
		!message_hidden(ui.hidden, msg.group, msg.id) &&
		!msg_blocked(ui, msg^) \
	)
}

@(private)
quick_react_message :: proc(ui: ^Ui_State) -> ^Msg_Ui {
	id, armed := ui.quick_react_target.?
	if !armed || id == "" {return nil}
	for &msg in ui.messages {
		if msg.id == id &&
		   msg.group == ui.quick_react_target_group &&
		   thread_contains(ui, msg.thread_of, msg.group) &&
		   quick_react_eligible(ui, &msg) {return &msg}
	}
	return nil
}

@(private)
quick_react_present :: proc(ui: ^Ui_State) {
	if ui.quick_react_visible == ui.quick_react_layout &&
	   ui.quick_react_visible_group == ui.quick_react_layout_group {return}
	delete(ui.quick_react_visible); delete(ui.quick_react_visible_group)
	ui.quick_react_visible = strings.clone(ui.quick_react_layout)
	ui.quick_react_visible_group = strings.clone(ui.quick_react_layout_group)
}

@(private)
reaction_emoji :: proc(text: string) -> string {
	if !strings.has_prefix(text, "+:") {
		return ""
	}
	code, ok := emoji_shortcode(text[1:])
	if !ok {
		return ""
	}
	if !query_ok(code) {
		for entry in emoji_catalog {
			if entry.emoji == code {
				return entry.emoji
			}
		}
		return ""
	}
	code = strings.to_lower(code, context.temp_allocator)
	if emoji_file_for(code) != "" {
		return fmt.tprintf(":%s:", code)
	}
	for builtin in BUILTIN_EMOJI {
		if builtin.code == code {
			return fmt.tprintf(":%s:", code)
		}
	}
	for entry in emoji_catalog {
		if _, rank := catalog_alias(entry.name, code); rank == 0 {
			return entry.emoji
		}
	}
	return ""
}

// Rebuild the candidate list from the caret's ":token". Exact hits
// come first, then prefix, then substring; custom codes lead each tier.
shortcode_update :: proc(ui: ^Ui_State) {
	ui.shortcode_active = false
	if ui.focus != .Compose || ui.ed_target != &ui.compose {
		return
	}
	_, _, head := field_sel(ui, &ui.compose)
	text := string(ui.compose[:])
	at, query, ok := detect_token(text, head, ':')
	if !ok && ui.editing == "" && len(ui.staged) == 0 {
		prefix := strings.trim_left_space(text[:head])
		if strings.has_prefix(prefix, "+:") && strings.trim_space(text[head:]) == "" {
			at, query, ok = head - len(prefix) + 1, prefix[2:], true
		}
	}
	if !ok || len(query) < SHORTCODE_QUERY_MIN || !query_ok(query) {
		ui.shortcode_dismissed = -1
		return
	}
	if ui.shortcode_dismissed == at {
		return
	}
	if ui.shortcode_at_b != at {
		ui.shortcode_sel = 0
		ui.shortcode_at_b = at
	}

	clear(&ui.shortcode_cands)
	q := strings.to_lower(query, context.temp_allocator)
	tiers: [SHORTCODE_TIERS][dynamic]Shortcode_Cand
	for &tier in tiers {
		tier = make([dynamic]Shortcode_Cand, context.temp_allocator)
	}
	custom, _ := picker_custom(q, .Check_Files)
	for entry in custom {
		rank := code_rank(strings.to_lower(entry.code, context.temp_allocator), q)
		append(&tiers[rank], Shortcode_Cand{code = entry.code})
	}
	for entry in emoji_catalog {
		if len(entry.pixels) == 0 {
			continue
		}
		alias, rank := catalog_alias(entry.name, q)
		if rank >= 0 && len(tiers[rank]) < SHORTCODE_CANDS_MAX {
			append(&tiers[rank], Shortcode_Cand{emoji = entry.emoji, code = alias})
		}
	}
	for tier in tiers {
		append(&ui.shortcode_cands, ..tier[:])
	}
	resize(&ui.shortcode_cands, min(len(ui.shortcode_cands), SHORTCODE_CANDS_MAX))
	if len(ui.shortcode_cands) == 0 {
		return
	}
	ui.shortcode_sel = clamp(ui.shortcode_sel, 0, len(ui.shortcode_cands) - 1)
	ui.shortcode_active = true
}

// Replace the token. A reaction keeps its leading '+' and needs no space.
shortcode_commit :: proc(ui: ^Ui_State, index: int) {
	ui.shortcode_active = false
	if index < 0 || index >= len(ui.shortcode_cands) {
		return
	}
	cand := ui.shortcode_cands[index]
	_, _, head := field_sel(ui, &ui.compose)
	at := ui.shortcode_at_b
	if at > head || head > len(ui.compose) {
		return
	}
	reaction := at > 0 && ui.compose[at - 1] == '+'
	insert := cand.emoji
	if insert == "" || reaction {
		insert = fmt.tprintf(":%s:", insert == "" ? cand.code : insert)
	}
	if !reaction {
		insert = fmt.tprintf("%s ", insert)
	}
	ed_begin(ui, &ui.compose)
	ui.ed.selection = {at, head}
	edit.input_text(&ui.ed, insert)
	ed_end(ui, &ui.compose)
}

// Keys and clicks while the popover is open; the handle_mention
// contract (true = Escape/Enter/click consumed, so Enter can't send).
handle_shortcode :: proc(ui: ^Ui_State) -> bool {
	shortcode_update(ui)
	if !ui.shortcode_active {
		return false
	}
	n := len(ui.shortcode_cands)
	if rl.IsKeyPressed(.ESCAPE) {
		ui.shortcode_dismissed = ui.shortcode_at_b
		ui.shortcode_active = false
		return true
	}
	if key_hit(.UP) {
		ui.shortcode_sel = (ui.shortcode_sel + n - 1) % n
	}
	if key_hit(.DOWN) {
		ui.shortcode_sel = (ui.shortcode_sel + 1) % n
	}
	if rl.IsKeyPressed(.ENTER) {
		shortcode_commit(ui, ui.shortcode_sel)
		return true
	}
	if mouse_released() {
		for _, i in ui.shortcode_cands {
			if nendo.pointer_over(nendo.id("ShortcodeCand", u32(i))) {
				shortcode_commit(ui, i)
				return true
			}
		}
	}
	return false
}

// The popover, floated above the composer like mention_popover.
shortcode_popover :: proc(ui: ^Ui_State) {
	if nendo.box(nendo.id("ShortcodePop"))(
	{
		width = nendo.fixed(280),
		direction = .Column,
		padding = nendo.pad(6),
		gap = 2,
		color = CARD,
		radius = rr(10),
		border = {color = ELEVATED_BORDER, width = bw()},
		floating = {
			attach_to = .Parent,
			z = 12,
			offset = {0, -8 - rise(nendo.id("ShortcodePop"))},
			attach = {element = .Left_Bottom, parent = .Left_Top},
		},
	},
	) {
		for cand, i in ui.shortcode_cands {
			sel := i == ui.shortcode_sel
			tex := len(cand.emoji) > 0 ? emoji_tex(cand.emoji) : custom_tex_by_code(cand.code)
			if nendo.box(nendo.id("ShortcodeCand", u32(i)))(
			{
				width = nendo.grow(),
				padding = nendo.pad(6),
				gap = 8,
				align = {y = .Center},
				color = sel ? SELECTED : (hovered() ? HOVER : {}),
				radius = rr(8),
			},
			) {
				if nendo.box(nendo.id("ShortcodeCandImg", u32(i)))(
				{width = nendo.fixed(22), aspect = 1, image = tex},
				) {}
				nendo.text(
					fmt.tprintf(":%s:", cand.code),
					{font = FONT_BODY, size = 13, color = sel ? ACCENT : TEXT},
				)
			}
		}
	}
}
