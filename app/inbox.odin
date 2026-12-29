package main

import marmot "../marmot"
import "core:slice"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "nendo"
import rl "sdlrl"

@(private)
INBOX_GAP :: u16(2)

@(private)
archive_row_height :: proc() -> f32 {
	return 60 + 2 * f32(chat_padding(12))
}

@(private)
Folder_Sort :: enum {
	Recent,
	Name,
	Unread,
}

@(private)
Inbox_Row :: struct {
	index:          int,
	key:            string,
	activity_at:    u64,
	top:            f32, // relative to InboxRows, including folder headers
	search_rank:    Search_Rank,
	pinned, unread: bool,
	archived:       bool,
}

@(private)
inbox_rows :: proc(ui: ^Ui_State, chats: []int, source: []Chat_Row_Ui = nil) -> []Inbox_Row {
	chat_source := source != nil ? source : ui.chats[:]
	rows := make([]Inbox_Row, len(chats), context.temp_allocator)
	for index, at in chats {
		rows[at] = inbox_item(ui, &chat_source[index], index)
	}
	slice.sort_by_cmp(rows, inbox_recent_compare)
	return rows
}

@(private = "file")
inbox_item :: proc(ui: ^Ui_State, chat: ^Chat_Row_Ui, index: int) -> Inbox_Row {
	return {
		index = index,
		key = chat.group_id,
		activity_at = chat.activity_at > 100_000_000_000 ? chat.activity_at / 1000 : chat.activity_at,
		pinned = ui.prefs.pinned[chat.group_id],
		unread = chat.unread > 0 || ui.prefs.unread_ids[chat.group_id],
		archived = chat.archived,
	}
}

@(private = "file")
inbox_recent_compare :: proc(a, b: Inbox_Row) -> slice.Ordering {
	if a.search_rank != b.search_rank {return a.search_rank > b.search_rank ? .Less : .Greater}
	if a.pinned != b.pinned {return a.pinned ? .Less : .Greater}
	if a.activity_at != b.activity_at {return a.activity_at > b.activity_at ? .Less : .Greater}
	if a.archived != b.archived {return a.archived ? .Greater : .Less}
	if a.index != b.index {return a.index < b.index ? .Less : .Greater}
	return .Equal
}

@(private = "file")
inbox_title_compare :: proc(a, b: string) -> slice.Ordering {
	a, b := a, b
	for len(a) > 0 && len(b) > 0 {
		x, x_len := utf8.decode_rune(a)
		y, y_len := utf8.decode_rune(b)
		if x != y {
			x, y = unicode.to_lower(x), unicode.to_lower(y)
			if x != y {return x < y ? .Less : .Greater}
		}
		a, b = a[x_len:], b[y_len:]
	}
	if len(a) == len(b) {return .Equal}
	return len(a) < len(b) ? .Less : .Greater
}

@(private)
inbox_all :: proc(ui: ^Ui_State) -> []Inbox_Row {
	chats := make([dynamic]int, 0, len(ui.chats), context.temp_allocator)
	for chat, index in ui.chats {if !chat.archived && !chat.search_only {append(&chats, index)}}
	return inbox_rows(ui, chats[:])
}

@(private)
inbox_sections :: proc(
	ui: ^Ui_State,
	rows: []Inbox_Row,
	allocator := context.temp_allocator,
	source: []Chat_Row_Ui = nil,
) -> (
	[]Folder_Section,
	[]Inbox_Row,
) {
	chat_source := source != nil ? source : ui.chats[:]
	sections := make([]Folder_Section, len(ui.prefs.folders) + 1, allocator)
	grouped := make([]Inbox_Row, len(rows), allocator)
	lookup := folder_lookup(ui)
	row_slots := make([]int, len(rows), context.temp_allocator)
	for row, index in rows {
		slot := chat_folder_slot(ui, &chat_source[row.index], lookup)
		row_slots[index] = slot
		sections[slot].count += 1
		if row.unread {sections[slot].unread += 1}
	}
	start := 0
	for &section in sections {section.start = start; start += section.count; section.count = 0}
	for row, index in rows {
		section := &sections[row_slots[index]]
		grouped[section.start + section.count] = row
		section.count += 1
	}
	if len(ui.prefs.folder_sorts) > 0 {
		for name, index in ui.prefs.folders {
			section := sections[index]
			if section.count < 2 {continue}
			members := grouped[section.start:section.start + section.count]
			for len(members) > 0 && members[0].pinned {members = members[1:]}
			#partial switch ui.prefs.folder_sorts[name] {
			case .Name:
				slice.sort_by_cmp_with_data(
					members,
					proc(a, b: Inbox_Row, data: rawptr) -> slice.Ordering {
						chats := (^[]Chat_Row_Ui)(data)^
						order := inbox_title_compare(chats[a.index].title, chats[b.index].title)
						return order != .Equal ? order : inbox_recent_compare(a, b)
					},
					&chat_source,
				)
			case .Unread:
				slice.sort_by_cmp(members, proc(a, b: Inbox_Row) -> slice.Ordering {
					if a.unread != b.unread {return a.unread ? .Less : .Greater}
					return inbox_recent_compare(a, b)
				})
			}
		}
	}
	return sections, grouped
}

@(private)
inbox_filter_rows :: proc(
	ui: ^Ui_State,
	lookup: Folder_Lookup,
) -> (
	rows: []Inbox_Row,
	total: int,
) {
	query := local_search(string(ui.sidebar_filter[:]))
	archive_limit := folder_needs_archive(ui.prefs, ui.chat_folder) ? len(ui.archived) : 0
	rows = make([]Inbox_Row, len(ui.chats) + archive_limit, context.temp_allocator)
	count := 0
	for &chat, i in ui.chats {
		if chat.archived || chat.search_only {continue}
		total += 1
		if ui.chat_folder != "" && !folder_member(ui, ui.chat_folder, &chat, lookup) {continue}
		rank := Search_Rank.None
		if query.phrase != "" {
			rank = local_search_rank(local_search_fold(chat.title), query)
			if i < len(ui.filter_hits) && ui.filter_hits[i] {rank = .Literal}
			if rank == .None {continue}
		}
		rows[count] = inbox_item(ui, &chat, i)
		rows[count].search_rank = rank
		count += 1
	}
	if archive_limit > 0 {
		for &chat, i in ui.archived {
			if !folder_member(ui, ui.chat_folder, &chat, lookup) {continue}
			total += 1
			rank := Search_Rank.None
			if query.phrase != "" {
				rank = local_search_rank(local_search_fold(chat.title), query)
				if strings.contains(
					local_search_fold(chat.preview),
					query.phrase,
				) {rank = .Literal}
				if rank == .None {continue}
			}
			rows[count] = inbox_item(ui, &chat, i)
			rows[count].search_rank = rank
			count += 1
		}
	}
	rows = rows[:count]
	slice.sort_by_cmp(rows, inbox_recent_compare)
	if query.phrase != "" || ui.chat_folder == "" {return}
	start := 0
	for start < len(rows) && rows[start].pinned {start += 1}
	#partial switch ui.prefs.folder_sorts[ui.chat_folder] {
	case .Name:
		slice.sort_by_cmp_with_data(
			rows[start:],
			proc(a, b: Inbox_Row, data: rawptr) -> slice.Ordering {
				ui := (^Ui_State)(data)
				a_title := a.archived ? ui.archived[a.index].title : ui.chats[a.index].title
				b_title := b.archived ? ui.archived[b.index].title : ui.chats[b.index].title
				cmp := inbox_title_compare(a_title, b_title)
				return cmp != .Equal ? cmp : inbox_recent_compare(a, b)
			},
			ui,
		)
	case .Unread:
		slice.sort_by_cmp(rows[start:], proc(a, b: Inbox_Row) -> slice.Ordering {
			if a.unread != b.unread {return a.unread ? .Less : .Greater}
			return inbox_recent_compare(a, b)
		})
	}
	return
}

@(private)
inbox_select_folder :: proc(ui: ^Ui_State, client: ^marmot.Client, name: string) {
	ui.chat_folder = ""
	for stored in ui.prefs.folders {
		if stored == name {
			ui.chat_folder = stored
			break
		}
	}
	clear(&ui.rail_rows)
	inbox_cursor_clear(ui)
	if data := nendo.scroll(nendo.id("ChatList")); data.found {data.position.y = 0}
	scroll_residual = {}
	if client != nil && ui.account_ref != "" && folder_needs_archive(ui.prefs, ui.chat_folder) {
		load_archived(client, ui)
	}
}

@(private)
inbox_draw_rows :: proc(ui: ^Ui_State, id: nendo.Id, rows: []Inbox_Row, height: f32) {
	window := nendo.virtual_rows(id, len(rows), height, gap = INBOX_GAP)
	for row in rows[window.first:window.end] {
		focused := ui.selected < 0 && ui.focus == .Compose && ui.inbox_cursor == row.key
		// Keyed by the chat rather than its slot: when activity reorders
		// the inbox, each row glides to its new place instead of jumping.
		// Filled like the rail beneath, so a row gliding past another
		// covers it instead of mixing the two rows' text.
		if nendo.box(nendo.id("InboxRowMove", nendo.id(row.key).id))(
		{
			width = nendo.grow(),
			height = nendo.fixed(height),
			color = PANEL,
			transition = layout_motion(),
		},
		) {
			if row.archived {
				archived_row(u32(len(ui.chats) + row.index), ui.archived[row.index], focused)
			} else {
				chat_row(
					u32(row.index),
					ui.chats[row.index],
					row.index == ui.selected,
					.Archive,
					focused,
				)
			}
		}
	}
}

@(private)
inbox_cycle :: proc(ui: ^Ui_State, client: ^marmot.Client, step: int) {
	if len(ui.rail_rows) == 0 || step == 0 {return}
	// A selection outside this filter enters from the nearest end.
	at := step > 0 ? step - 1 : step
	if ui.selected >= 0 && ui.selected < len(ui.chats) {
		selected := ui.chats[ui.selected].group_id
		for row, pos in ui.rail_rows {
			if row.key == selected {at = pos + step; break}
		}
	}
	row := ui.rail_rows[(at + len(ui.rail_rows)) %% len(ui.rail_rows)]
	inbox_reveal(row)
	inbox_open(ui, client, row)
}

@(private = "file")
inbox_reveal :: proc(row: Inbox_Row) {
	owner := nendo.id("ChatList")
	view := nendo.scroll(owner)
	if !view.found {
		owner = nendo.id("RailContent")
		view = nendo.scroll(owner)
	}
	clip, list := nendo.element(owner), nendo.element(nendo.id("InboxRows"))
	if view.found && clip.found && list.found {
		// Recover the content position before applying any unlaid-out scroll input.
		top := list.rect.y + row.top - clip.rect.y - view.clip.offset.y + view.position.y
		height := row.archived ? archive_row_height() : chat_row_height()
		delta := clamp(top, 0, max(0, view.viewport.height - height)) - top
		view.position.y = clamp(
			view.position.y + delta,
			-max(0, view.content.height - view.viewport.height),
			0,
		)
		scroll_residual = {}
	}
}

@(private = "file")
inbox_open :: proc(ui: ^Ui_State, client: ^marmot.Client, row: Inbox_Row) {
	ui.page = .Chats
	if row.archived {
		select_archived_chat(ui, client, row.index, from_folder = true)
	} else {
		select_chat(ui, client, row.index)
	}
}

@(private)
inbox_shortcuts :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if !ctrl_down() {return}
	step := 0
	if rl.IsKeyPressed(.TAB) {
		step = shift_down() ? -1 : 1
	} else if ui.page == .Chats &&
	   shift_down() &&
	   !modal_open(ui) &&
	   !ui.new_chat_open &&
	   !ui.add_account_open {
		if key_hit(.UP) {step = -1}
		if key_hit(.DOWN) {step = 1}
	}
	if step != 0 {inbox_cycle(ui, client, step)}
}

@(private)
inbox_cursor_clear :: proc(ui: ^Ui_State) {
	delete(ui.inbox_cursor)
	ui.inbox_cursor = ""
}

@(private)
inbox_cursor_pos :: proc(ui: ^Ui_State) -> int {
	if ui.inbox_cursor != "" {
		for row, i in ui.rail_rows {
			if row.key == ui.inbox_cursor {return i}
		}
	}
	return -1
}

@(private)
inbox_overview_keys :: proc(ui: ^Ui_State, client: ^marmot.Client) -> bool {
	if ui.page != .Chats ||
	   ui.selected >= 0 ||
	   ui.focus != .Compose ||
	   ui.ctx_open ||
	   ui.row_menu >= 0 ||
	   ui.member_menu >= 0 ||
	   ui.picker_open ||
	   ui.folder_menu_open ||
	   ui.folder_open ||
	   ui.new_chat_open ||
	   ui.add_account_open ||
	   modal_open(ui) {
		return false
	}
	enter := rl.IsPlainKeyPressed(.ENTER)
	up := rl.IsPlainKeyPressed(.UP, repeat = true)
	down := rl.IsPlainKeyPressed(.DOWN, repeat = true)
	step := up ? -1 : down ? 1 : 0
	if step == 0 && !enter {return false}
	if len(ui.rail_rows) == 0 || !nendo.element(nendo.id("InboxRows")).found {return false}
	at := inbox_cursor_pos(ui)
	if enter && at >= 0 {
		inbox_open(ui, client, ui.rail_rows[at])
		return true
	}
	if step == 0 {return false}
	last := len(ui.rail_rows) - 1
	if at < 0 {
		at = step > 0 ? 0 : last
	} else {
		at = clamp(at + step, 0, last)
	}
	row := ui.rail_rows[at]
	if ui.inbox_cursor != row.key {
		inbox_cursor_clear(ui)
		ui.inbox_cursor = strings.clone(row.key)
	}
	inbox_reveal(row)
	return true
}
