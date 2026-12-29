package main

import marmot "../marmot"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import "nendo"
import rl "sdlrl"

@(private)
Sticker_Page :: enum {
	Library,
	AddPack,
	Pack,
	Detail,
}

@(private)
Sticker_Control :: enum {
	Normal,
	Selected,
	Primary,
	Danger,
}

@(private)
sticker_control :: proc(
	id: string,
	index: u32,
	label: string,
	style := Sticker_Control.Normal,
	pad: u16 = 10,
) {
	if nendo.box(nendo.id(id, index))(
	{
		height = nendo.fixed(tap_size() ? tap_min() : 34),
		padding = {left = pad, right = pad},
		align = {y = .Center},
		color = style == .Primary ? ACCENT : style == .Selected ? SELECTED : hovered() ? HOVER : ROW_BG,
		radius = rr(7),
	},
	) {
		if hovered() {cursor_raise(.Pointer)}
		nendo.text(
			label,
			{
				font = FONT_BODY,
				size = 13,
				color = style == .Primary ? ON_ACCENT : style == .Danger ? DANGER : TEXT,
			},
		)
	}
}

@(private)
sticker_copy :: proc(
	id: u32,
	text: string,
	width: f32,
	size: u16 = 14,
	color: nendo.Color = TEXT_DIM,
) {
	if nendo.box(nendo.id("StickerCopy", id))(
	{width = nendo.fixed(width), direction = .Column, gap = 2},
	) {
		for line in wrapped_lines(text, width, size, .Plain) {
			nendo.text(
				text[line.start:line.end],
				{font = FONT_BODY, size = size, color = color, wrap = .None},
			)
		}
	}
}

// What is happening plus an indeterminate bar, for MDK calls that can wait
// on relays.
@(private)
sticker_progress :: proc(id, label: string) {
	if nendo.box(nendo.id(id))({direction = .Column, gap = 4}) {
		nendo.text(label, {font = FONT_BODY, size = 13, color = TEXT_DIM})
		nendo.text(
			tr("Progress is indeterminate."),
			{font = FONT_BODY, size = 11, color = TEXT_LO},
		)
		busy_bar(fmt.tprintf("%sBar", id))
	}
}

@(private)
sticker_pack_index :: proc(ui: ^Ui_State, coordinate: string) -> int {
	for pack, i in ui.sticker_packs {if pack.coordinate == coordinate {return i}}
	return -1
}

@(private)
sticker_label :: proc(ui: ^Ui_State, ref: Sticker_Ref) -> string {
	for items in ([][]Sticker_Item{ui.sticker_preview[:], ui.stickers[:]}) {
		for item in items {
			if item.ref.pack == ref.pack && item.ref.code == ref.code && item.ref.sha == ref.sha {
				return item.label
			}
		}
	}
	return ref.code
}

@(private)
message_sticker :: proc(index: u32, msg: Msg_Ui) {
	// A personal sticker, and a pack sticker sent before MDK owned packs,
	// carry their art as an attachment.
	tex: ^rl.Texture2D
	for slot in msg.attachments {
		if slot.kind != .Sticker {continue}
		tex = slot.view.(^rl.Texture2D) or_continue
		break
	}
	// Pack art is MDK's to fetch; personal art exists only if you saved it.
	if tex == nil {
		tex =
			msg.sticker.pack != "" ? sticker_texture(msg.sticker) : sticker_textures[msg.sticker.sha]
	}
	if nendo.box(nendo.id("MessageSticker", index))({direction = .Column, gap = 4}) {
		if hovered() {cursor_raise(.Pointer)}
		if tex != nil {
			ratio := f32(tex.width) / f32(max(1, tex.height))
			if nendo.box(nendo.id_local("MessageStickerArt"))(
			{
				width = nendo.fixed(min(att_w(), min(220, 220 * ratio))),
				aspect = ratio,
				image = tex,
				user_data = rawptr(STICKER_IMAGE),
			},
			) {}
		} else {
			nendo.text(
				tr("Sticker unavailable. Click to view options."),
				{font = FONT_BODY, size = 13, color = TEXT_DIM},
			)
		}
		nendo.text(
			msg.sticker.pack == "" ? tr("Save sticker") : tr("View sticker pack"),
			{font = FONT_BODY, size = 11, color = TEXT_LO},
		)
	}
}

@(private)
sticker_set_page :: proc(ui: ^Ui_State, page: Sticker_Page) {
	ui.sticker_page = page
	ui.sticker_scroll_reset = true
}

@(private)
sticker_show :: proc(ui: ^Ui_State, ref: Sticker_Ref) {
	sticker_library_open(ui)
	if ui.picker_open {close_picker(ui)}
	ui.sticker_open = true
	sticker_set_page(ui, ref.pack != "" ? .Pack : ref.sha != "" ? .Detail : .Library)
	ui.sticker_error = ""
	sticker_ref_free(ui.sticker_selected)
	ui.sticker_selected = sticker_ref_clone(ref)
	sticker_pack_free(ui.sticker_pack)
	ui.sticker_pack = {}
	for item in ui.sticker_preview {sticker_item_free(item)}
	clear(&ui.sticker_preview)
	clear(&ui.sticker_input); clear(&ui.sticker_name)
	append(&ui.sticker_name, ref.code)
	ui.sticker_focus = 0
	if ref.pack != "" {sticker_open_pack(ui, ref.pack)}
}

// `input` is a coordinate, naddr or pack link; MDK parses and validates it.
@(private)
sticker_open_pack :: proc(ui: ^Ui_State, input: string) {
	input := strings.trim_space(input)
	if input == "" {ui.sticker_error = N_("Enter a valid pack link or address."); return}
	if sticker_busy(ui, .Pack) {return}
	for item in ui.sticker_preview {sticker_item_free(item)}
	clear(&ui.sticker_preview)
	sticker_pack_free(ui.sticker_pack)
	ui.sticker_pack = {
		coordinate = strings.clone(input),
	}
	ui.sticker_error = ""
	if index := sticker_pack_index(ui, input); index >= 0 {
		ui.sticker_pack.title = strings.clone(ui.sticker_packs[index].title)
		for item in ui.stickers {if item.ref.pack == input {append(&ui.sticker_preview, sticker_item_clone(item))}}
		sticker_set_page(ui, .Pack)
		return
	}
	job := sticker_job_add(.Pack, ui.account_ref)
	job.input = strings.clone(input)
}

@(private)
sticker_matches :: proc(ui: ^Ui_State) -> []int {
	indices := make([dynamic]int, context.temp_allocator)
	filter := strings.to_lower(string(ui.picker_filter[:]), context.temp_allocator)
	// MDK recognizes pack stickers only in kind 9; thread messages are kind 1111.
	in_thread := thread_cur(ui) != ""
	for item, i in ui.stickers {
		if in_thread && item.ref.pack != "" {continue}
		switch ui.sticker_filter {
		case "":
		case "recent":
			if !slice.contains(ui.sticker_recent[:], item.ref.sha) {continue}
		case "personal":
			if item.ref.pack != "" {continue}
		case:
			if item.ref.pack != ui.sticker_filter {continue}
		}
		if filter != "" &&
		   !strings.contains(strings.to_lower(item.label, context.temp_allocator), filter) &&
		   !strings.contains(
				   strings.to_lower(item.ref.code, context.temp_allocator),
				   filter,
			   ) {continue}
		append(&indices, i)
	}
	return indices[:]
}

@(private)
Sticker_Tile_State :: enum {
	Normal,
	Focused,
}

@(private = "file")
STICKER_PICK_TILE :: f32(80)
@(private = "file")
STICKER_PICK_GAP :: u16(4)
@(private = "file")
STICKER_PICK_STEP :: STICKER_PICK_TILE + f32(STICKER_PICK_GAP)

@(private = "file")
sticker_columns :: proc(width: f32) -> int {
	return max(1, int(width / STICKER_PICK_STEP))
}

@(private)
sticker_tile :: proc(
	id: string,
	index: int,
	item: Sticker_Item,
	state: Sticker_Tile_State,
	size: f32 = STICKER_PICK_TILE,
) {
	if nendo.box(nendo.id(id, u32(index)))(
	{
		width = nendo.fixed(size),
		height = nendo.fixed(size),
		direction = .Column,
		align = {x = .Center, y = .Center},
		gap = 3,
		color = state == .Focused ? SELECTED : (hovered() ? HOVER : {}),
		radius = rr(6),
	},
	) {
		tex := sticker_texture(item.ref)
		if tex != nil {
			ratio := f32(tex.width) / f32(max(tex.height, 1))
			if nendo.box(nendo.id_local("StickerArt"))(
			{
				width = nendo.fixed(min(size - 16, (size - 16) * ratio)),
				aspect = ratio,
				image = tex,
				user_data = rawptr(STICKER_IMAGE),
			},
			) {}
		} else {nendo.text(
				item.ref.sha in sticker_textures ? "?" : "…",
				{size = 18, color = TEXT_LO},
			)}
		if hovered() {tooltip(item.label); cursor_raise(.Pointer)}
	}
}

@(private)
sticker_pack_tabs :: proc(ui: ^Ui_State) {
	for pack, i in ui.sticker_packs {
		sticker_control(
			"StickerPack",
			u32(i),
			pack.title,
			ui.sticker_filter == pack.coordinate ? .Selected : .Normal,
		)
	}
}

@(private)
sticker_picker :: proc(ui: ^Ui_State, size: nendo.Dimensions) {
	show_packs := thread_cur(ui) == "" && len(ui.sticker_packs) > 0
	// Keep the single scrolling strip on short screens to leave room for tiles.
	separate := show_packs && size.height >= (tap_size() ? 440 : 360)
	filter_pad: u16 = size.width < 320 ? 4 : 10
	if nendo.box(nendo.id("StickerPacks"))(
	{
		width = nendo.grow(),
		height = nendo.fixed(tap_size() ? tap_min() : 34),
		gap = 6,
		clip = {x = true, scroll = true},
	},
	) {
		sticker_control("StickerAll", 0, tr("All"), ui.sticker_filter == "" ? .Selected : .Normal)
		sticker_control("StickerManage", 0, tr("Manage"))
		sticker_control(
			"StickerRecent",
			0,
			tr("Recent"),
			ui.sticker_filter == "recent" ? .Selected : .Normal,
			filter_pad,
		)
		sticker_control(
			"StickerPersonal",
			0,
			tr("Your stickers"),
			ui.sticker_filter == "personal" ? .Selected : .Normal,
			filter_pad,
		)
		if show_packs && !separate {sticker_pack_tabs(ui)}
	}
	scrollbar(nendo.id("StickerPacks"), 13)
	if separate {
		if nendo.box(nendo.id("StickerPackTabs"))(
		{
			width = nendo.grow(),
			height = nendo.fixed(tap_size() ? tap_min() : 34),
			gap = 6,
			clip = {x = true, scroll = true},
		},
		) {
			sticker_pack_tabs(ui)
		}
		scrollbar(nendo.id("StickerPackTabs"), 13)
	}
	if nendo.box(nendo.id("PickerSearch"))(
	{
		width = nendo.grow(),
		height = nendo.fixed(tap_size() ? tap_min() : 34),
		padding = nendo.pad(8),
		color = ROW_BG,
		radius = rr(6),
	},
	) {
		field_text(
			ui,
			"PickerSearch",
			&ui.picker_filter,
			tr("Search stickers"),
			ui.focus == .Picker,
			13,
			TEXT_LO,
		)
	}
	matches := sticker_matches(ui)
	if len(matches) == 0 {ui.sticker_reveal = false}
	grid := nendo.id(len(matches) == 0 ? "StickerEmptyGrid" : "StickerGrid")
	if nendo.box(grid)(
	{
		width = nendo.grow(),
		height = nendo.grow(min = 44, max = max(44, size.height)),
		direction = .Column,
		clip = {y = true, scroll = true},
	},
	) {
		if len(matches) == 0 {
			if sticker_busy(ui, .Load) || sticker_busy(ui, .Sync) {
				sticker_progress("StickerPickerBusy", tr("Loading your sticker packs…"))
			} else {
				nendo.text(
					tr(
						len(ui.picker_filter) > 0 ? N_("No matching stickers.") : N_("No stickers here yet. Choose Manage to add stickers or sticker packs."),
					),
					{font = FONT_BODY, size = 13, color = TEXT_DIM},
				)
			}
		} else {
			columns := sticker_columns(size.width)
			count := (len(matches) + columns - 1) / columns
			if ui.sticker_reveal {ui.sticker_focus = clamp(ui.sticker_focus, 0, len(matches) - 1)}
			rows := nendo.virtual_rows(
				nendo.id("StickerRows"),
				count,
				STICKER_PICK_TILE,
				gap = STICKER_PICK_GAP,
			)
			for row in rows.first ..< rows.end {
				start := row * columns
				if nendo.box(nendo.id("StickerRow", u32(start)))(
				{gap = STICKER_PICK_GAP, height = nendo.fixed(STICKER_PICK_TILE)},
				) {
					for at in start ..< min(start + columns, len(matches)) {sticker_tile("StickerPick", matches[at], ui.stickers[matches[at]], at == ui.sticker_focus ? .Focused : .Normal)}
				}
			}
		}
	}
	scrollbar(grid, 13)
	if sticker_pack_index(ui, ui.sticker_filter) >=
	   0 {sticker_control("StickerViewPack", 0, tr("View sticker pack"))}
}

@(private)
sticker_resolve_scroll :: proc(ui: ^Ui_State) -> bool {
	if !ui.sticker_reveal {return false}
	ui.sticker_reveal = false
	if !ui.picker_open || !ui.sticker_tab {return false}

	view := nendo.scroll(nendo.id("StickerGrid"))
	if !view.found || view.viewport.height <= 0 {return false}
	// The pack footer and window size can change the viewport on this frame.
	top := f32(ui.sticker_focus / sticker_columns(view.viewport.width)) * STICKER_PICK_STEP
	return reveal_scroll_span(view, top, STICKER_PICK_TILE)
}

// A pack sticker goes through MDK with the composer's reply and armed effect.
// A personal sticker is first read from the vault, then sent as an encrypted
// attachment, which also works inside a thread.
@(private)
sticker_send :: proc(ui: ^Ui_State, client: ^marmot.Client, item: Sticker_Item) {
	if ui.selected < 0 || ui.editing != "" {return}
	if new_send_paused(ui) || thread_send_paused(ui) {return}
	root := thread_cur(ui)
	if item.ref.pack != "" && root != "" {return}
	if item.ref.pack == "" {
		job := sticker_job_add(.Send, ui.account_ref)
		job.item = sticker_item_clone(item)
		job.group = strings.clone(composer_message_group(ui))
		job.root = strings.clone(root)
		job.reply = strings.clone(ui.replying)
		job.effect = ui.fx_armed
	} else {
		info := profile_info(client, ui.account_ref)
		send_ticket += 1
		append(
			&ui.pending,
			Pending_Send {
				ticket = send_ticket,
				visible_since = time.tick_now(),
				account_ref = strings.clone(ui.account_ref),
				group_id = strings.clone(composer_message_group(ui)),
				sender = strings.clone(info.name != "" ? info.name : "you"),
				sticker = sticker_ref_clone(item.ref),
				effect = ui.fx_armed,
				reply_to = strings.clone(ui.replying),
			},
		)
		spawn_send(ui, client, &ui.pending[len(ui.pending) - 1])
		ui.scroll_pending = true
	}
	clear_reply(ui)
	ui.fx_armed = 0
	close_picker(ui)
	for sha, i in ui.sticker_recent {if sha == item.ref.sha {delete(sha); ordered_remove(&ui.sticker_recent, i); break}}
	inject_at(&ui.sticker_recent, 0, strings.clone(item.ref.sha))
	if len(ui.sticker_recent) > 24 {delete(pop(&ui.sticker_recent))}
	sticker_save_library(ui)
}

@(private)
handle_sticker_picker :: proc(ui: ^Ui_State, client: ^marmot.Client) {
	if ui.focus == .Picker {edit_text(ui, &ui.picker_filter)}
	if field_mouse(ui, &ui.picker_filter, "PickerSearch") {ui.focus = .Picker}
	if clicked_indexed("StickerManage", 0) {sticker_show(ui, {}); return}
	if clicked_indexed("StickerViewPack", 0) {
		ref := Sticker_Ref {
			pack = strings.clone(ui.sticker_filter),
		}
		defer sticker_ref_free(ref)
		sticker_show(ui, ref); return
	}
	if clicked_indexed(
		"StickerPersonal",
		0,
	) {delete(ui.sticker_filter); ui.sticker_filter = strings.clone("personal")}
	if clicked_indexed(
		"StickerRecent",
		0,
	) {delete(ui.sticker_filter); ui.sticker_filter = strings.clone("recent")}
	if clicked_indexed("StickerAll", 0) {delete(ui.sticker_filter); ui.sticker_filter = ""}
	for pack, i in ui.sticker_packs {
		if clicked_indexed(
			"StickerPack",
			u32(i),
		) {delete(ui.sticker_filter); ui.sticker_filter = strings.clone(pack.coordinate)}
	}
	matches := sticker_matches(ui)
	// The search field spans the grid width even when there are no results.
	columns := sticker_columns(nendo.element(nendo.id("PickerSearch")).rect.width)
	step :=
		int(rl.IsKeyPressed(.RIGHT)) -
		int(rl.IsKeyPressed(.LEFT)) +
		columns * (int(rl.IsKeyPressed(.DOWN)) - int(rl.IsKeyPressed(.UP)))
	ui.sticker_focus = clamp(ui.sticker_focus + step, 0, max(0, len(matches) - 1))
	if rl.IsKeyPressed(.TAB) && len(matches) > 0 {
		sticker_show(ui, ui.stickers[matches[ui.sticker_focus]].ref)
		return
	}
	if step != 0 && len(matches) > 0 {
		ui.sticker_reveal = true
		scroll_residual = {}
		if fling_id.id == nendo.id("StickerGrid").id {fling_vel = {}}
	}
	for index, at in matches {
		if rl.IsMouseButtonPressed(.RIGHT) &&
		   nendo.pointer_over(
			   nendo.id("StickerPick", u32(index)),
		   ) {sticker_show(ui, ui.stickers[index].ref); return}
		if clicked_indexed("StickerPick", u32(index)) ||
		   at == ui.sticker_focus &&
			   rl.IsKeyPressed(.ENTER) {sticker_send(ui, client, ui.stickers[index]); return}
	}
	if rl.IsKeyPressed(.ESCAPE) ||
	   mouse_released() && !nendo.pointer_over(nendo.id("PickerPanel")) {close_picker(ui)}
}

@(private = "file")
STICKER_GALLERY_TILE :: f32(104)
@(private = "file")
STICKER_GALLERY_GAP :: u16(8)

@(private = "file")
sticker_gallery :: proc(ui: ^Ui_State, width: f32, personal: []int = nil) {
	preview := ui.sticker_page == .Pack
	items := preview ? ui.sticker_preview[:] : ui.stickers[:]
	count := preview ? len(items) : len(personal)
	if count == 0 {return}
	tile_id := preview ? "StickerPreviewTile" : "StickerLibraryItem"
	columns := max(1, int(width / (STICKER_GALLERY_TILE + f32(STICKER_GALLERY_GAP))))
	// The page scrolls the gallery together with its headings and trailing copy.
	if nendo.box(nendo.id_local("StickerGallery"))({width = nendo.grow(), direction = .Column}) {
		rows := nendo.virtual_rows(
			nendo.id_local("StickerGalleryRows"),
			(count + columns - 1) / columns,
			STICKER_GALLERY_TILE,
			gap = STICKER_GALLERY_GAP,
		)
		for row in rows.first ..< rows.end {
			start := row * columns
			if nendo.box(nendo.id_local("StickerGalleryRow", u32(row)))(
			{height = nendo.fixed(STICKER_GALLERY_TILE), gap = STICKER_GALLERY_GAP},
			) {
				for at in start ..< min(start + columns, count) {
					index := preview ? at : personal[at]
					item := items[index]
					state: Sticker_Tile_State =
						preview && item.ref.sha == ui.sticker_selected.sha ? .Focused : .Normal
					sticker_tile(tile_id, index, item, state, STICKER_GALLERY_TILE)
				}
			}
		}
	}
}

@(private)
sticker_panel :: proc(ui: ^Ui_State) {
	panel := nendo.id("StickerPanel")
	if ui.sticker_scroll_reset {
		ui.sticker_scroll_reset = false
		if data := nendo.scroll(panel); data.found {data.position^ = {}}
		cancel_drag_scroll(panel)
		if scroll_drag.container == panel.id ||
		   scroll_thumb_pressed(nendo.id("ScrollThumb", panel.id)) {
			scroll_drag = {
				container = panel.id,
				cancelled = true,
			}
		}
		if nendo.pointer_over(panel) {scroll_residual = {}}
	}
	width := modal_w(panel, 640)
	if nendo.box(panel)(
	{
		width = nendo.fixed(width),
		height = nendo.fixed(
			modal_h(ui.sticker_page == .AddPack ? 300 : ui.sticker_page == .Detail ? 520 : 640),
		),
		direction = .Column,
		padding = nendo.pad(16),
		gap = 16,
		clip = {y = true, scroll = true},
		color = CARD,
		radius = rr(12),
		border = {color = CARD_BORDER, width = bw()},
		floating = {
			attach_to = .Root,
			z = 15,
			attach = {element = .Center_Center, parent = .Center_Center},
		},
	},
	) {
		if nendo.box(nendo.id("StickerHeader"))(
		{width = nendo.grow(), gap = 10, align = {y = .Center}},
		) {
			if ui.sticker_page != .Library {sticker_control("StickerBack", 0, tr("Back"))}
			if nendo.box(nendo.id("StickerTitle"))({width = nendo.grow()}) {
				title := tr("Stickers")
				if ui.sticker_page == .AddPack {title = tr("Add pack")}
				if ui.sticker_page ==
				   .Pack {title = ui.sticker_pack.title != "" ? ui.sticker_pack.title : tr("Sticker pack")}
				if ui.sticker_page == .Detail {title = tr("Sticker")}
				if ui.sticker_page == .Pack {
					sticker_copy(6, title, width - 184, 18, TEXT)
				} else {nendo.text(title, {font = FONT_TITLE, size = 20, color = TEXT})}
			}
			sticker_control("StickerClose", 0, tr("Close"))
		}
		if ui.sticker_page == .Library {
			if nendo.box(nendo.id("StickerLibraryActions"))({gap = 8}) {
				sticker_control("StickerImport", 0, tr("Import image"))
				sticker_control("StickerAddPack", 0, tr("Add pack"), .Primary)
			}
		}
		if nendo.box(nendo.id("StickerContent", u32(ui.sticker_page)))(
		{width = nendo.grow(), height = nendo.grow(min = 44), direction = .Column, gap = 12},
		) {
			switch ui.sticker_page {
			case .Library:
				counts := make([]int, len(ui.sticker_packs), context.temp_allocator)
				covers := make([]^rl.Texture2D, len(ui.sticker_packs), context.temp_allocator)
				pack_indices := make(map[string]int, context.temp_allocator)
				for pack, i in ui.sticker_packs {pack_indices[pack.coordinate] = i}
				for item in ui.stickers {
					if i, found := pack_indices[item.ref.pack]; found {
						counts[i] += 1
						if covers[i] == nil {covers[i] = sticker_texture(item.ref)}
					}
				}
				if sticker_busy(ui, .Load) ||
				   sticker_busy(
					   ui,
					   .Sync,
				   ) {sticker_progress("StickerSyncBusy", tr("Loading your sticker packs…"))}
				if len(ui.sticker_packs) > 0 {eyebrow(tr("YOUR PACKS"))}
				for pack, i in ui.sticker_packs {
					if nendo.box(nendo.id("StickerLibraryPack", u32(i)))(
					{
						width = nendo.grow(),
						padding = nendo.pad(12),
						gap = 12,
						align = {y = .Center},
						color = hovered() ? HOVER : ROW_BG,
						radius = rr(8),
					},
					) {
						if hovered() {cursor_raise(.Pointer)}
						cover := covers[i]
						if nendo.box(nendo.id_local("PackCover"))(
						{
							width = nendo.fixed(52),
							height = nendo.fixed(52),
							align = {x = .Center, y = .Center},
						},
						) {
							if cover != nil {
								ratio := f32(cover.width) / f32(max(cover.height, 1))
								if nendo.box(nendo.id_local("PackCoverArt"))(
								{
									width = nendo.fixed(min(48, 48 * ratio)),
									aspect = ratio,
									image = cover,
								},
								) {}
							}
						}
						if nendo.box(nendo.id_local("PackLabel"))(
						{width = nendo.grow(), direction = .Column, gap = 6},
						) {
							copy_id := 0x100 + u32(i) * 2
							sticker_copy(copy_id, pack.title, width - 156, 15, TEXT)
							// The gallery needs this height before nendo arranges the page.
							sticker_copy(
								copy_id + 1,
								fmt.tprintf(tr("Stickers: %d"), counts[i]),
								width - 156,
								12,
							)
						}
						nendo.text("›", {font = FONT_BODY, size = 22, color = TEXT_DIM})
					}
				}
				eyebrow(tr("YOUR STICKERS"))
				personal := make([dynamic]int, context.temp_allocator)
				for item, i in ui.stickers {if item.ref.pack == "" {append(&personal, i)}}
				if len(personal) ==
				   0 {sticker_copy(0, tr("Import an image to make your first sticker."), width - 40)}
				sticker_gallery(ui, width - 32, personal[:])
			case .AddPack:
				sticker_copy(
					1,
					tr("Paste a pack link to preview its stickers before adding it."),
					width - 40,
					15,
				)
				if nendo.box(nendo.id("StickerInput"))(
				{
					width = nendo.grow(),
					height = nendo.fixed(42),
					padding = nendo.pad(10),
					color = ROW_BG,
					radius = rr(7),
				},
				) {
					field_text(
						ui,
						"StickerInput",
						&ui.sticker_input,
						tr("Pack link or address"),
						true,
						14,
						TEXT_LO,
					)
				}
				if sticker_busy(
					ui,
					.Pack,
				) {sticker_progress("StickerLookupBusy", tr("Looking up the pack…"))}
			case .Pack:
				loading := sticker_busy(ui, .Pack)
				if ui.sticker_selected.sha != "" {
					found := false
					for item in ui.sticker_preview {found ||= item.ref.sha == ui.sticker_selected.sha && item.ref.code == ui.sticker_selected.code}
					if !loading &&
					   !found {sticker_copy(2, tr("This sticker is not in the current pack."), width - 40, 13)}
				}
				if loading {sticker_progress("StickerPackBusy", tr("Looking up the pack…"))}
				if len(ui.sticker_preview) > 0 {
					nendo.text(
						fmt.tprintf(tr("Stickers: %d"), len(ui.sticker_preview)),
						{font = FONT_BODY, size = 13, color = TEXT_DIM},
					)
					sticker_gallery(ui, width - 32)
					sticker_copy(3, tr("Click a sticker for a larger preview."), width - 40, 13)
				}
			case .Detail:
				// Personal art is local only; a received one may still be its attachment.
				tex: ^rl.Texture2D
				if ui.sticker_selected.pack != "" {
					tex = sticker_texture(ui.sticker_selected)
				} else {
					tex = sticker_textures[ui.sticker_selected.sha]
					if tex ==
					   nil {view, _ := media_cached(.Sticker, ui.sticker_selected.sha); tex = (^rl.Texture2D)(view)}
				}
				if nendo.box(nendo.id("StickerPreviewStage"))(
				{
					width = nendo.grow(),
					height = nendo.fixed(min(280, width - 32)),
					align = {x = .Center, y = .Center},
					color = ROW_BG,
					radius = rr(10),
				},
				) {
					if tex != nil {
						ratio := f32(tex.width) / f32(max(tex.height, 1))
						size := min(240, width - 64)
						if nendo.box(nendo.id("StickerDetailArt"))(
						{
							width = nendo.fixed(min(size, size * ratio)),
							aspect = ratio,
							image = tex,
							user_data = rawptr(STICKER_IMAGE),
						},
						) {}
					} else {nendo.text(
							tr("Loading…"),
							{font = FONT_BODY, size = 14, color = TEXT_DIM},
						)}
				}
				if ui.sticker_selected.pack == "" {
					nendo.text(tr("Sticker name"), {font = FONT_BODY, size = 13, color = TEXT_DIM})
					if nendo.box(nendo.id("StickerName"))(
					{
						width = nendo.grow(),
						height = nendo.fixed(42),
						padding = nendo.pad(10),
						color = ROW_BG,
						radius = rr(7),
					},
					) {
						field_text(
							ui,
							"StickerName",
							&ui.sticker_name,
							tr("Sticker name"),
							true,
							14,
							TEXT_LO,
						)
					}
				} else {sticker_copy(
						4,
						sticker_label(ui, ui.sticker_selected),
						width - 40,
						15,
						TEXT,
					)}
			}
			if ui.sticker_error != "" {
				sticker_copy(5, tr(ui.sticker_error), width - 40, 13, DANGER)
				if ui.sticker_page != .AddPack {sticker_control("StickerRetry", 0, tr("Retry"))}
			}
		}
		if nendo.box(nendo.id("StickerFooter"))(
		{width = nendo.grow(), gap = 8, align = {y = .Center}},
		) {
			if ui.sticker_page ==
			   .AddPack {sticker_control("StickerLookup", 0, tr("Preview pack"), .Primary)}
			if ui.sticker_page == .Pack ||
			   ui.sticker_page == .Detail && ui.sticker_selected.pack != "" {
				if sticker_pack_index(ui, ui.sticker_pack.coordinate) >= 0 {
					nendo.text(
						tr("Added to your stickers"),
						{font = FONT_BODY, size = 13, color = TEXT_DIM},
					)
					if nendo.box(nendo.id("StickerFooterGap"))({width = nendo.grow()}) {}
					sticker_control(
						"StickerRemovePack",
						0,
						tr(sticker_busy(ui, .Uninstall) ? N_("Removing…") : N_("Remove pack")),
						.Danger,
					)
				} else if len(ui.sticker_preview) >
				   0 {sticker_control("StickerInstall", 0, tr(sticker_busy(ui, .Install) ? N_("Adding…") : N_("Add pack")), .Primary)}
			}
			if ui.sticker_page == .Detail && ui.sticker_selected.pack == "" {
				sticker_control("StickerSave", 0, tr("Save sticker"), .Primary)
				for item in ui.stickers {
					if item.ref.pack == "" && item.ref.sha == ui.sticker_selected.sha {
						sticker_control("StickerRemove", 0, tr("Remove sticker"), .Danger); break
					}
				}
			}
		}
	}
	scrollbar(panel, 16)
}

@(private)
handle_sticker_panel :: proc(ui: ^Ui_State) {
	if clicked_indexed("StickerBack", 0) ||
	   rl.IsKeyPressed(.ESCAPE) && ui.sticker_page != .Library {
		if ui.sticker_page == .Detail && ui.sticker_selected.pack != "" {
			sticker_set_page(ui, .Pack)
		} else {sticker_show(ui, {})}
		return
	}
	if rl.IsKeyPressed(.ESCAPE) ||
	   clicked_indexed("StickerClose", 0) ||
	   mouse_released() && !nendo.pointer_over(nendo.id("StickerPanel")) {
		ui.sticker_open = false; ui.picking_sticker = false; ui.focus = .Compose; return
	}
	if !ui.sticker_loaded {
		if clicked_indexed("StickerRetry", 0) {ui.sticker_error = ""; sticker_library_open(ui)}
		return
	}
	if clicked_indexed("StickerAddPack", 0) {sticker_set_page(ui, .AddPack); return}
	for pack, i in ui.sticker_packs {
		if clicked_indexed(
			"StickerLibraryPack",
			u32(i),
		) {sticker_show(ui, {pack = pack.coordinate}); return}
	}
	items := ui.sticker_page == .Pack ? ui.sticker_preview[:] : ui.stickers[:]
	for item, i in items {
		id := ui.sticker_page == .Pack ? "StickerPreviewTile" : "StickerLibraryItem"
		if !clicked_indexed(id, u32(i)) {continue}
		sticker_ref_free(ui.sticker_selected)
		ui.sticker_selected = sticker_ref_clone(item.ref)
		clear(&ui.sticker_name); append(&ui.sticker_name, item.label)
		sticker_set_page(ui, .Detail)
		return
	}
	if ui.sticker_page == .AddPack {
		edit_text(ui, &ui.sticker_input); field_mouse(ui, &ui.sticker_input, "StickerInput")
		if clicked_indexed("StickerLookup", 0) ||
		   rl.IsKeyPressed(.ENTER) {sticker_open_pack(ui, string(ui.sticker_input[:]))}
	}
	if ui.sticker_page == .Detail && ui.sticker_selected.pack == "" {
		edit_text(ui, &ui.sticker_name); field_mouse(ui, &ui.sticker_name, "StickerName")
	}
	if clicked_indexed("StickerImport", 0) {ui.picking_sticker = true; rl.OpenFileDialog(false)}
	if clicked_indexed("StickerRemove", 0) {
		for i := len(ui.stickers) - 1; i >= 0; i -= 1 {
			if ui.stickers[i].ref.sha == ui.sticker_selected.sha &&
			   ui.stickers[i].ref.pack ==
				   "" {sticker_item_free(ui.stickers[i]); ordered_remove(&ui.stickers, i)}
		}
		sticker_save_library(ui); sticker_show(ui, {}); return
	}
	if clicked_indexed("StickerSave", 0) {
		label := strings.trim_space(string(ui.sticker_name[:]))
		if len(label) == 0 ||
		   utf8.rune_count_in_string(label) >
			   64 {ui.sticker_error = N_("Enter a sticker name of 1 to 64 characters."); return}
		for &item in ui.stickers {
			if item.ref.sha == ui.sticker_selected.sha && item.ref.pack == "" {
				delete(item.label); delete(item.ref.code)
				item.label, item.ref.code = strings.clone(label), strings.clone(label)
				sticker_save_library(ui); sticker_show(ui, {}); return
			}
		}
		// Save a received personal sticker from its downloaded attachment.
		for msg in ui.messages {
			if msg.sticker.sha != ui.sticker_selected.sha {continue}
			for slot in msg.attachments {
				if slot.key != ui.sticker_selected.sha {continue}
				job := sticker_job_add(.Receive)
				job.item = {
					ref = {sha = strings.clone(slot.key), code = strings.clone(label)},
					label = strings.clone(label),
					mime = strings.clone(media_type_for(slot.name)),
				}
				return
			}
		}
		ui.sticker_error = N_(
			"Couldn't save the sticker. Wait for its image to load and try again.",
		)
	}
	coordinate := ui.sticker_pack.coordinate
	if clicked_indexed("StickerInstall", 0) &&
	   !sticker_busy(ui, .Install) &&
	   sticker_pack_index(ui, coordinate) < 0 {
		job := sticker_job_add(.Install, ui.account_ref)
		job.input = strings.clone(coordinate)
	}
	if clicked_indexed("StickerRemovePack", 0) && !sticker_busy(ui, .Uninstall) {
		job := sticker_job_add(.Uninstall, ui.account_ref)
		job.input = strings.clone(coordinate)
	}
	if clicked_indexed("StickerRetry", 0) {
		ui.sticker_error = ""
		if coordinate != "" && len(ui.sticker_preview) == 0 {
			input := strings.clone(coordinate); defer delete(input)
			sticker_open_pack(ui, input)
			return
		}
		// Forget failed artwork so its tiles download again.
		failed := make([dynamic]string, context.temp_allocator)
		for sha, tex in sticker_textures {if tex == nil {append(&failed, sha)}}
		for sha in failed {
			key, _ := delete_key(&sticker_requested, sha); delete(key)
			key, _ = delete_key(&sticker_textures, sha); delete(key)
		}
		if ui.sticker_page == .Library &&
		   !sticker_busy(ui, .Sync) {sticker_job_add(.Sync, ui.account_ref)}
	}
}
