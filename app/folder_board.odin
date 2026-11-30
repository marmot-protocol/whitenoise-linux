package main

import "core:fmt"
import "core:strings"

import "nendo"
import rl "sdlrl"

@(private)
Board_Drag_Kind :: enum {
	None,
	Folder,
}

@(private)
Board_Drag :: struct {
	kind:   Board_Drag_Kind,
	folder: int,
	from:   [2]f32,
	active: bool,
	target: int, // insertion slot, or -1 outside the list's scroll view
}

@(private = "file")
BOARD_ROW_H :: f32(72)
@(private = "file")
BOARD_GAP :: u16(8)
@(private = "file")
BOARD_STRIDE :: BOARD_ROW_H + f32(BOARD_GAP)
@(private = "file")
BOARD_EDGE :: f32(32)
@(private = "file")
BOARD_ACTION_W :: f32(48)

@(private = "file")
BOARD_ICON_FOLDER :: "\U000f0256"
@(private = "file")
BOARD_ICON_MENU :: "\U000f01d9"

@(private = "file")
board_create_at: int = -1

@(private)
folder_board_create :: proc(ui: ^Ui_State) {
	board_create_at = len(ui.prefs.folders)
	open_folder_modal(ui)
}

@(private)
folder_board_reveal_created :: proc(ui: ^Ui_State) -> bool {
	if board_create_at < 0 {return false}
	if ui.page != .Settings || ui.settings_section != .Folders {
		board_create_at = -1
		return false
	}
	if ui.folder_open {return false}
	index := board_create_at
	board_create_at = -1
	if index >= len(ui.prefs.folders) {return false}
	scroll := nendo.scroll(nendo.id("SettingsPage"))
	if !scroll.found || !nendo.element(nendo.id("FolderBoard")).found {return false}
	// The new row can be below the mounted window; its position is still known.
	top := f32(SETTINGS_FOLDERS_INSET) + f32(index) * BOARD_STRIDE
	target := clamp(scroll.position.y, -top, max(-top, scroll.viewport.height - top - BOARD_ROW_H))
	target = clamp(target, -max(0, scroll.content.height - scroll.viewport.height), 0)
	if scroll.position.y == target {return false}
	scroll.position.y = target
	scroll_jumped = true
	return true
}

@(private = "file")
board_mouse :: proc() -> [2]f32 {
	if test_pointer_on {return test_pointer / UI_ZOOM}
	return transmute([2]f32)rl.GetMousePosition() / UI_ZOOM
}

@(private = "file")
board_row_at_pointer :: proc(ui: ^Ui_State) -> (int, bool) {
	id := nendo.id("FolderBoard")
	if !nendo.pointer_over(id) {return 0, false}
	index := int((nendo.pointer().position.y - nendo.element(id).rect.y) / BOARD_STRIDE)
	return index,
		index >= 0 &&
		index < len(ui.prefs.folders) &&
		nendo.pointer_over(nendo.id("BoardHead", u32(index)))
}

@(private)
folder_board_grip_at_pointer :: proc(ui: ^Ui_State) -> bool {
	if ui.page != .Settings || ui.settings_section != .Folders || ui.folder_open {return false}
	index, found := board_row_at_pointer(ui)
	return found && nendo.pointer_over(nendo.id("BoardGrip", u32(index)))
}

@(private = "file")
board_folder_slot :: proc(p: [2]f32, list, view: nendo.Rect, count: int) -> int {
	if p.x < list.x || p.x >= list.x + list.width || p.y < view.y || p.y >= view.y + view.height {
		return -1
	}
	return clamp(int((p.y - list.y + BOARD_STRIDE - BOARD_ROW_H / 2) / BOARD_STRIDE), 0, count)
}

@(private = "file")
board_autoscroll :: proc(y: f32, view: nendo.Rect) {
	scroll := nendo.scroll(nendo.id("SettingsPage"))
	if !scroll.found {return}
	edge := min(BOARD_EDGE, view.height / 2)
	depth: f32
	if y < view.y + edge {depth = view.y + edge - y}
	if y > view.y + view.height - edge {depth = view.y + view.height - edge - y}
	if depth == 0 {return}
	speed := clamp(abs(depth) * 15, 120, 1500)
	span := max(0, scroll.content.height - scroll.viewport.height)
	target := clamp(scroll.position.y + (depth > 0 ? speed : -speed) * anim_dt, -span, 0)
	if scroll.position.y != target {
		scroll.position.y = target
		anim_moving += 1
	}
}

@(private = "file")
board_drop :: proc(ui: ^Ui_State) {
	drag := ui.board_drag
	folders := ui.prefs.folders[:]
	from, to := drag.folder, drag.target
	if from >= len(folders) || to < 0 {return}
	if to > from {to -= 1}
	if to == from {return}
	name := folders[from]
	if to < from {
		copy(folders[to + 1:from + 1], folders[to:from])
	} else {
		copy(folders[from:to], folders[from + 1:to + 1])
	}
	folders[to] = name
	save_settings(ui)
}

@(private)
handle_folder_board :: proc(ui: ^Ui_State) -> bool {
	drag := &ui.board_drag
	if drag.kind == .Folder {
		list := nendo.element(nendo.id("FolderBoard"))
		view := nendo.element(nendo.id("SettingsPage"))
		if !list.found || !view.found || rl.IsKeyPressed(.ESCAPE) {
			drag^ = {}
			return true
		}
		p := board_mouse()
		delta := p - drag.from
		drag.active = drag.active || delta.x * delta.x + delta.y * delta.y > DRAG_MIN * DRAG_MIN
		if drag.active {
			drag.target = board_folder_slot(p, list.rect, view.rect, len(ui.prefs.folders))
		}
		if rl.IsMouseButtonDown(.LEFT) && !forced_release {
			if drag.active {board_autoscroll(p.y, view.rect)}
		} else {
			if drag.active && (rl.IsMouseButtonReleased(.LEFT) || forced_release) {board_drop(ui)}
			drag^ = {}
		}
		return true
	}

	context_press := rl.IsMouseButtonPressed(.RIGHT) || long_pressed
	if !mouse_pressed() && !mouse_released() && !context_press {return false}
	index, found := board_row_at_pointer(ui)
	if !found {return false}
	grip := nendo.pointer_over(nendo.id("BoardGrip", u32(index)))
	menu := nendo.id("BoardMenu", u32(index))
	if mouse_pressed() && grip {
		drag^ = {
			kind   = .Folder,
			folder = index,
			from   = board_mouse(),
			target = -1,
		}
		return true
	}
	if context_press || (mouse_released() && nendo.pointer_over(menu)) {
		folder_menu_at(ui, ui.prefs.folders[index], menu)
		return true
	}
	if mouse_released() {
		if !grip {open_folder_modal(ui, rename = index)}
		return true
	}
	return false
}

@(private)
folder_board :: proc(ui: ^Ui_State, width: f32) {
	if nendo.box(nendo.id("FolderBoard"))({width = nendo.grow(), direction = .Column}) {
		rows := nendo.virtual_rows(
			nendo.id("BoardRows"),
			len(ui.prefs.folders),
			BOARD_ROW_H,
			BOARD_GAP,
		)
		if rows.first < rows.end {
			counts := folder_counts(ui)
			for i in rows.first ..< rows.end {
				board_header(ui, i, counts[i], width)
			}
		}
	}
	if ui.board_drag.active {
		board_ghost(ui)
	}
}

@(private = "file")
board_header :: proc(ui: ^Ui_State, index, count: int, width: f32) {
	drag := ui.board_drag
	held := drag.active && drag.folder == index
	marker: nendo.Border
	if drag.active && drag.target != drag.folder && drag.target != drag.folder + 1 {
		if drag.target == index {marker = {
				color = ACCENT,
				width = {top = 2},
			}}
		if drag.target == len(ui.prefs.folders) && index + 1 == drag.target {
			marker = {
				color = ACCENT,
				width = {bottom = 2},
			}
		}
	}
	left :: 16
	right :: 12
	icon_w :: 24
	label_gap :: 12
	label_width := max(0, width - left - right - icon_w - label_gap - 2 * BOARD_ACTION_W)
	name := ui.prefs.folders[index]
	if nendo.box(nendo.id("BoardHead", u32(index)))(
	{
		width = nendo.grow(),
		height = nendo.fixed(BOARD_ROW_H),
		padding = {left = left, right = right},
		align = {y = .Center},
		color = held ? SELECTED : (!drag.active && hovered() ? HOVER : ROW_BG),
		border = marker,
		radius = rr(4),
	},
	) {
		if nendo.box()({width = nendo.fixed(icon_w), align = {x = .Center, y = .Center}}) {
			if ui.prefs.folder_icons[name] != 0 || name in ui.prefs.folder_colors {
				folder_icon(ui, name, 22)
			} else {
				nendo.text(BOARD_ICON_FOLDER, {font = FONT_ICON, size = 28, color = TEXT_DIM})
			}
		}
		if nendo.box(nendo.id("BoardHeadName", u32(index)))(
		{
			width = nendo.grow(),
			direction = .Column,
			padding = {left = label_gap},
			gap = 4,
			clip = {x = true},
		},
		) {
			nendo.text(
				text_ellipsis(folder_label(ui, name), label_width, FONT_BODY, 16),
				{font = FONT_BODY, size = 16, color = TEXT, wrap = .None},
			)
			info := fmt.tprintf(tr(count == 1 ? N_("%d chat") : N_("%d chats")), count)
			if description := strings.trim_space(ui.prefs.folder_descriptions[name]);
			   description != "" {
				info = fmt.tprintf("%s · %s", info, description)
			}
			nendo.text(
				text_ellipsis(info, label_width, FONT_BODY, 14),
				{font = FONT_BODY, size = 14, color = TEXT_DIM, wrap = .None},
			)
		}
		board_icon_action(
			nendo.id("BoardGrip", u32(index)),
			"",
			tr("Drag to reorder"),
			drag.active,
		)
		board_icon_action(
			nendo.id("BoardMenu", u32(index)),
			BOARD_ICON_MENU,
			tr("Folder actions"),
			drag.active,
		)
	}
}

@(private = "file")
board_icon_action :: proc(id: nendo.Id, icon, label: string, dragging: bool) {
	if nendo.box(id)(
	{
		width = nendo.fixed(BOARD_ACTION_W),
		height = nendo.fixed(BOARD_ACTION_W),
		align = {x = .Center, y = .Center},
		color = !dragging && hovered() ? HOVER : {},
		radius = rr(24),
	},
	) {
		if icon != "" {
			nendo.text(icon, {font = FONT_ICON, size = 24, color = TEXT_DIM})
		} else if nendo.box()({direction = .Column, gap = 2}) {
			for _ in 0 ..< 2 {
				if nendo.box()(
				{width = nendo.fixed(16), height = nendo.fixed(2), color = TEXT_DIM},
				) {}
			}
		}
		if !dragging && hovered() {tooltip(label)}
	}
}

@(private = "file")
board_ghost :: proc(ui: ^Ui_State) {
	drag := ui.board_drag
	if drag.folder >= len(ui.prefs.folders) {return}
	label := folder_label(ui, ui.prefs.folders[drag.folder])
	p := board_mouse()
	if nendo.box(nendo.id("BoardGhost"))(
	{
		width = nendo.fit(max = 280),
		padding = {left = 12, right = 12, top = 8, bottom = 8},
		gap = 8,
		align = {y = .Center},
		floating = {
			attach_to = .Root,
			offset = {p.x + 14, p.y + 10},
			z = 20,
			pointer = .Passthrough,
		},
		color = CARD,
		border = {color = ACCENT, width = bw()},
		radius = rr(8),
	},
	) {
		nendo.text(BOARD_ICON_FOLDER, {font = FONT_ICON, size = 16, color = TEXT_DIM})
		nendo.text(
			text_ellipsis(label, 232, FONT_BODY, 14),
			{font = FONT_BODY, size = 14, color = TEXT, wrap = .None},
		)
	}
	cursor_raise(.Grabbing)
}
