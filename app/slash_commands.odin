package main

import "core:strings"
import "core:text/edit"

import "nendo"
import rl "sdlrl"

@(private = "file")
SHRUG :: "¯\\_(ツ)_/¯"

@(private = "file")
Slash_Id :: enum u8 {
	Poll,
	Attach,
	Effect,
	Emoji,
	GM,
	Location,
	Person,
	Shrug,
	Stickers,
	Time,
}

@(private = "file")
Slash_Trigger :: enum {
	Pick,
	Exact,
}

@(private = "file")
Slash_Command :: struct {
	name:    string,
	action:  Composer_Action,
	trigger: Slash_Trigger,
	insert:  string,
	preview: string,
}

@(private = "file")
SLASH_COMMANDS := [Slash_Id]Slash_Command {
	.Poll = {name = "/poll", action = .Poll, trigger = .Exact},
	.Attach = {name = "/attach", action = .Files},
	.Effect = {name = "/effect", action = .Effect},
	.Emoji = {name = "/emoji", action = .Emoji},
	.GM = {name = "/gm", action = .GM},
	.Location = {name = "/location", action = .Location},
	.Shrug = {name = "/shrug", insert = `¯\\\_(ツ)\_/¯`, preview = SHRUG},
	.Stickers = {name = "/stickers", action = .Stickers},
	.Person = {name = "/person", trigger = .Exact},
	.Time = {name = "/time", action = .Timestamp, trigger = .Exact},
}

@(private)
Slash_Menu :: struct {
	rows:                       [len([Slash_Id]u8)]Slash_Id,
	count, query_len, selected: int,
	dismissed, people:          bool,
	profile:                    nendo.Id,
}

@(private)
slash_open :: proc(ui: ^Ui_State) -> bool {
	return(
		(ui.slash.count > 0 || ui.slash.people) &&
		!ui.slash.dismissed &&
		!ui.poll_open &&
		!ui.timestamp.open &&
		ui.focus == .Compose &&
		ui.editing == "" &&
		!ui.search_open &&
		!ui.show_members &&
		!ui.ctx_open &&
		!ui.compose_more &&
		!ui.fx_open &&
		!ui.picker_open &&
		len(rl.Preedit()) == 0 &&
		!modal_open(ui) \
	)
}

@(private = "file")
slash_matches :: proc(draft: string) -> (menu: Slash_Menu) {
	if !strings.has_prefix(draft, "/") {
		return
	}
	for command, i in SLASH_COMMANDS {
		if len(draft) <= len(command.name) &&
		   strings.equal_fold(draft, command.name[:len(draft)]) {
			menu.rows[menu.count] = i
			menu.count += 1
		}
	}
	menu.query_len = menu.count > 0 ? len(draft) : 0
	return
}

@(private = "file")
slash_pick :: proc(ui: ^Ui_State, row: Slash_Id) {
	command := SLASH_COMMANDS[row]
	ui.slash = {}
	if command.insert != "" {
		ed_begin(ui, &ui.compose)
		ui.ed.selection = {len(ui.compose), 0}
		// Keep the backslash and underscores literal in Markdown.
		edit.input_text(&ui.ed, command.insert)
		ed_end(ui, &ui.compose)
		return
	}
	if thread_send_paused(ui) {return}
	ed_set(ui, &ui.compose, "")
	if row == .Person {
		drop_draft(ui)
		ui.slash.people = true
		if scroll := nendo.scroll(nendo.id("SlashMenu")); scroll.found {scroll.position.y = 0}
		if len(ui.contacts) == 0 {contacts_load(ui, g_client)}
		return
	}
	drop_draft(ui)
	perform_composer_action(ui, command.action)
}

@(private)
handle_slash_menu :: proc(ui: ^Ui_State, typed_len: int) -> bool {
	menu := &ui.slash
	if menu.people {
		if len(ui.compose) == 0 && slash_open(ui) {return handle_slash_people(ui)}
		menu^ = {}
	}
	was_dismissed := menu.dismissed
	next := slash_matches(string(ui.compose[:]))
	if next.query_len != menu.query_len || next.rows != menu.rows || next.count != menu.count {
		menu^ = next
		if scroll := nendo.scroll(nendo.id("SlashMenu")); scroll.found {
			scroll.position.y = 0
		}
	}
	if !slash_open(ui) {
		return false
	}
	if rl.IsKeyPressed(.ESCAPE) {
		menu.dismissed = true
		return true
	}
	if !shortcut_down() && !shift_down() {
		if !was_dismissed && menu.query_len == typed_len && menu.count == 1 {
			command := SLASH_COMMANDS[menu.rows[0]]
			if command.trigger == .Exact && menu.query_len == len(command.name) {
				slash_pick(ui, menu.rows[0])
				return true
			}
		}
		step := int(key_hit(.DOWN)) - int(key_hit(.UP))
		if step != 0 {
			menu.selected = (menu.selected + step + menu.count) % menu.count
			row := u32(menu.rows[menu.selected])
			scroll_into_view(nendo.id("SlashMenu"), nendo.id("SlashRow", row))
			return true
		}
		if rl.IsKeyPressed(.TAB) {
			slash_pick(ui, menu.rows[menu.selected])
			return true
		}
	}
	if rl.IsEnterPressed() {
		slash_pick(ui, menu.rows[menu.selected])
		return true
	}
	if mouse_released() {
		for row in menu.rows[:menu.count] {
			id := nendo.id("SlashRow", u32(row))
			if menu_press == id && nendo.pointer_over(id) {
				slash_pick(ui, row)
				return true
			}
		}
	}
	return false
}

@(private)
slash_popover :: proc(ui: ^Ui_State) {
	box, box_ok := element_box(nendo.id("ComposeBox"))
	field, field_ok := element_box(nendo.id("ComposeClip"))
	if !box_ok || !field_ok {
		return
	}
	id := nendo.id("SlashMenu")
	defer scrollbar(id, 13)
	width := fit_w(320, 8)
	x, _ := panel_pos(field.x, 0, width + 8, 0)
	row_h := ui.slash.people || tap_size() ? tap_min() : 26
	y := box.y - 6
	limit := min(260, max(row_h + 8, y - 8))
	if nendo.box(id)(
	{
		width = nendo.fixed(width),
		height = nendo.fit(max = limit),
		direction = .Column,
		padding = nendo.pad(4),
		clip = {y = true, scroll = true},
		color = CARD,
		radius = rr(10),
		border = {color = ELEVATED_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			attach = {element = .Left_Bottom},
			offset = {x, max(y, limit + 8)},
			z = 12,
		},
	},
	) {
		if ui.slash.people {
			slash_people(ui, width)
			return
		}
		for row, i in ui.slash.rows[:ui.slash.count] {
			command := SLASH_COMMANDS[row]
			if row == .Person {command.preview = tr("Insert profile")}
			row_id := nendo.id("SlashRow", u32(row))
			menu_press_mark(row_id)
			if nendo.box(row_id)(
			{
				width = nendo.grow(),
				height = nendo.fixed(row_h),
				padding = {left = 8, right = 8},
				gap = 8,
				align = {y = .Center},
				color = i == ui.slash.selected ? SELECTED : (hovered() ? HOVER : {}),
				radius = rr(6),
			},
			) {
				desc :=
					command.preview != "" ? command.preview : tr(COMPOSER_ACTIONS[command.action].name)
				name_w := rl.MeasureTextLine(FONT_MONO, 14, command.name, 0).x
				nendo.text(command.name, {font = FONT_MONO, size = 14, color = TEXT, wrap = .None})
				nendo.text(
					text_ellipsis(desc, max(0, width - 40 - name_w), FONT_BODY, 12),
					{font = FONT_BODY, size = 12, color = TEXT_DIM, wrap = .None},
				)
			}
		}
	}
}

// Contacts can be replaced or reordered between press and release.
@(private = "file")
slash_person_id :: proc(contact: Contact_Ui) -> nendo.Id {
	return nendo.id("SlashPerson", nendo.id(contact.id_hex).id)
}

@(private = "file")
slash_people :: proc(ui: ^Ui_State, width: f32) {
	if len(ui.contacts) == 0 {
		nendo.text(
			contacts_job != nil ? tr("Loading your contacts") : tr("No contacts yet"),
			{font = FONT_BODY, size = 12, color = TEXT_DIM},
		)
		return
	}
	rows := contact_order(ui, ui.contacts[:])
	height := tap_min()
	window := nendo.virtual_rows(nendo.id("SlashPeople"), len(rows), height)
	for i in window.first ..< window.end {
		contact := ui.contacts[rows[i].idx]
		id := slash_person_id(contact)
		menu_press_mark(id)
		if nendo.box(id)(
		{
			width = nendo.grow(),
			height = nendo.fixed(height),
			padding = {left = 8, right = 8},
			direction = .Column,
			align = {y = .Center},
			color = ui.slash.profile == id ? SELECTED : (hovered() ? HOVER : {}),
			radius = rr(6),
		},
		) {
			label := text_ellipsis(contact_label(ui, contact), width - 32, FONT_BODY, 13)
			nendo.text(label, {font = FONT_BODY, size = 13, color = TEXT, wrap = .None})
			nendo.text(npub_tail(contact.npub), {font = FONT_MONO, size = 11, color = TEXT_DIM})
		}
	}
}

@(private = "file")
handle_slash_people :: proc(ui: ^Ui_State) -> bool {
	if rl.IsKeyPressed(.ESCAPE) {
		ui.slash = {}
		return true
	}
	step := int(key_hit(.DOWN)) - int(key_hit(.UP))
	pick := rl.IsEnterPressed() || rl.IsKeyPressed(.TAB)
	click := mouse_released() && nendo.pointer_over(nendo.id("SlashMenu"))
	if step == 0 && !pick && !click {return false}
	rows := contact_order(ui, ui.contacts[:])
	if len(rows) == 0 {return true}
	selected := -1
	for row, i in rows {
		id := slash_person_id(ui.contacts[row.idx])
		if id == ui.slash.profile {selected = i}
		if click && menu_press == id && nendo.pointer_over(id) {
			selected, pick = i, true
			break
		}
	}
	if step != 0 {
		if selected < 0 && step < 0 {selected = 0}
		selected = (selected + step + len(rows)) % len(rows)
		ui.slash.profile = slash_person_id(ui.contacts[rows[selected].idx])
		if scroll := nendo.scroll(nendo.id("SlashMenu")); scroll.found {
			height := tap_min()
			top := f32(selected) * height
			bottom := top + height + 8
			scroll.position.y = clamp(scroll.position.y, -top, max(-top, scroll.viewport.height - bottom))
		}
	} else if pick && selected >= 0 && !thread_send_paused(ui) {
		npub := hex_npub(ui.contacts[rows[selected].idx].id_hex)
		defer delete(npub)
		if npub == "" {
			toast(ui, tr("This key has a typo."))
			return true
		}
		ui.slash = {}
		ref := strings.concatenate({"nostr:", npub, " "}, context.temp_allocator)
		ed_insert(ui, &ui.compose, ref)
	}
	return true
}
