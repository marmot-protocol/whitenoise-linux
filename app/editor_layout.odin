package main

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

import "nendo"
import rl "sdlrl"

// Cells own no text or textures. Preedit occupies space but has an empty
// source range, so a pointer inside it always maps to the insertion point.
@(private)
Editor_Cell :: struct {
	start, end: int,
	right:      f32,
	pre_start, pre_end: i32,
	kind:       enum {Text, Chip, Emoji, Preedit},
}

@(private)
Editor_Layout :: struct {
	size:   u16,
	tile:   f32,
	masked, has_chip: bool,
	cells:  [dynamic]Editor_Cell,
	first:  [dynamic]int,
	lines:  [dynamic][2]int,
}

// Recorded only during a live frame. Each layout pass replaces the hit map
// before input dispatch; no text, masks or temporary slices survive the frame.
@(private)
field_hits: map[u32]Editor_Layout

@(private)
editor_row :: proc(layout: ^Editor_Layout, i: int) -> []Editor_Cell {
	end := i + 1 < len(layout.first) ? layout.first[i + 1] : len(layout.cells)
	return layout.cells[layout.first[i]:end]
}

@(private)
editor_hit :: proc(layout: ^Editor_Layout, row: int, x: f32) -> int {
	left: f32
	for cell in editor_row(layout, row) {
		if x < (left + cell.right) / 2 {return cell.start}
		left = cell.right
	}
	return layout.lines[row][1]
}

@(private)
editor_x :: proc(cells: []Editor_Cell, head: int) -> f32 {
	x: f32
	for cell in cells {
		if cell.end > head {break}
		x = cell.right
	}
	return x
}

@(private)
editor_resolve :: proc(
	layout: ^Editor_Layout,
	text: string,
	size: u16,
	width: f32,
	mode: Wrap_Mode,
	head: int,
	preedit: string,
	masked := false,
	keep := 0,
) {
	layout.size, layout.tile, layout.masked = size, f32(size) + 4, masked
	layout.has_chip = false
	start, first, cut := 0, 0, 0
	if keep > 0 {
		start, first = layout.lines[keep][0], layout.first[keep]
	}
	resize(&layout.lines, keep)
	resize(&layout.first, keep)
	resize(&layout.cells, first)
	pen: f32
	previous: rune
	pre := 0
	for at := start; at < len(text) || pre < len(preedit) && at == head; {
		composing := at == head && pre < len(preedit)
		if width > 0 && !composing && text[at] == '\n' {
			append(&layout.lines, [2]int{start, at})
			append(&layout.first, first)
			at += 1
			start, first, pen, previous = at, len(layout.cells), 0, 0
			continue
		}
		cell := Editor_Cell{start = at, end = at}
		cluster: string
		if composing {
			it := utf8.decode_grapheme_iterator_make(preedit[pre:])
			cluster, _, _ = rl.grapheme_iterate(&it)
			cell.kind, cell.pre_start = .Preedit, i32(pre)
			pre += max(1, len(cluster))
			cell.pre_end = i32(pre)
		} else if text[at] < 0x80 && (at + 1 == len(text) || text[at + 1] < 0x80) {
			cell.end += 1
			cluster = text[at:cell.end]
		} else {
			it := utf8.decode_grapheme_iterator_make(text[at:])
			cluster, _, _ = rl.grapheme_iterate(&it)
			cell.end = at + max(1, len(cluster))
		}
		r, _ := utf8.decode_rune_in_string(cluster)
		advance: f32
		if masked {
			advance = rl.MeasureTextLine(FONT_BODY, size, "*", 0).x
		} else if mode == .Compose && cell.kind != .Preedit {
			if end, w := compose_atom(text, at); end > at {
				cell.kind, cell.end, advance = .Chip, end, w
				layout.has_chip = true
			} else if tex := text_emoji(cluster); tex != nil {
				cell.kind = .Emoji
				advance, _ = emoji_tile_w(tex, layout.tile)
			}
		}
		if !masked && (cell.kind == .Text || cell.kind == .Preedit) {
			if len(cluster) == 1 && r < 0x80 {
				advance = rl.MeasureAsciiAdvance(FONT_BODY, size, cluster[0])
			} else {
				advance = rl.MeasureTextLine(FONT_BODY, size, cluster, 0).x
			}
		}
		if previous == ' ' || (previous >= 0x2E80 || r >= 0x2E80) && wrap_cjk_break(previous, r) {
			cut = len(layout.cells)
		}
		if width > 0 && len(layout.cells) > first && pen + advance > width {
			// Move a partial word to the next row without measuring it again.
			if cut <= first || r == ' ' || pen - layout.cells[cut - 1].right + advance > width {
				cut = len(layout.cells)
			}
			last := layout.cells[cut - 1]
			append(&layout.lines, [2]int{start, last.end})
			append(&layout.first, first)
			first, start = cut, last.end
			pen -= last.right
			for &tail in layout.cells[first:] {tail.right -= last.right}
		}
		pen += advance
		cell.right = pen
		append(&layout.cells, cell)
		at, previous = cell.end, r
	}
	append(&layout.lines, [2]int{start, len(text)})
	append(&layout.first, first)
}

@(private)
field_layout :: proc(text: string, size: u16, head: int, preedit: string, masked := false) -> (layout: Editor_Layout) {
	layout.lines.allocator = context.temp_allocator
	layout.first.allocator = context.temp_allocator
	layout.cells.allocator = context.temp_allocator
	editor_resolve(&layout, text, size, 0, .Plain, head, preedit, masked)
	return
}

@(private)
compose_cache: struct {
	text:         string,
	width, scale, text_scale: f32,
	mode:         Wrap_Mode,
	layout:       Editor_Layout,
	composing:    bool,
}

@(private)
compose_cache_forget :: proc() {
	allocator := runtime.default_context().allocator
	if compose_cache.mode == .Plain {mem.zero_slice(transmute([]u8)compose_cache.text)}
	delete(compose_cache.text, allocator)
	delete(compose_cache.layout.lines)
	delete(compose_cache.layout.first)
	delete(compose_cache.layout.cells)
	compose_cache = {}
}

@(private)
compose_layout :: proc(text: string, width: f32 = 0, mode: Wrap_Mode = .Compose, head := -1, preedit := "") -> ^Editor_Layout {
	width := width > 0 ? width : compose_wrap_w()
	cache := &compose_cache
	layout := &cache.layout
	// Chips depend on live profile labels. Never reuse their advances
	// after a name change, even if the draft bytes are identical.
	keep := 0
	if cache.width == width && cache.scale == UI_SCALE && cache.mode == mode &&
	   cache.text_scale == rl.TextScale && layout.size == BODY_FS &&
	   !cache.composing && preedit == "" && !layout.has_chip {
		if cache.text == text {return layout}
		prefix := 0
		for prefix < min(len(cache.text), len(text)) &&
		    cache.text[prefix] == text[prefix] {prefix += 1}
		// Reflow the previous row too: deleting a space can pull a word
		// back. A newly completed mention can replace several rows.
		for prefix > 0 && text[prefix - 1] != ' ' && text[prefix - 1] != '\n' {prefix -= 1}
		for line, i in layout.lines {
			if line[1] >= prefix {keep = max(i - 1, 0); break}
		}
	}
	// Only geometry and the committed draft survive the frame. Profile
	// lookups still use the caller's allocator, never the process heap.
	allocator := runtime.default_context().allocator
	layout.lines.allocator = allocator
	layout.first.allocator = allocator
	layout.cells.allocator = allocator
	editor_resolve(layout, text, BODY_FS, width, mode, head, preedit, keep = keep)
	if cache.text != text || cache.mode != mode {
		if cache.mode == .Plain {mem.zero_slice(transmute([]u8)cache.text)}
		delete(cache.text, allocator)
		cache.text = strings.clone(text, allocator)
	}
	cache.width, cache.scale, cache.mode = width, UI_SCALE, mode
	cache.text_scale = rl.TextScale
	cache.composing = preedit != ""
	return layout
}

@(private)
compose_lines :: proc(text: string, width: f32 = 0, mode: Wrap_Mode = .Compose) -> [][2]int {
	return compose_layout(text, width, mode).lines[:]
}

// Coalesce adjacent glyphs, but never split a grapheme or chip at a
// selection edge. Fixed run boxes keep their origin on the measured grid.
@(private)
editor_paint :: proc(
	layout: ^Editor_Layout, row: int, text, preedit: string, lo, hi, head: int,
	selection: nendo.Id, caret_h: f32,
) {
	cells := editor_row(layout, row)
	left: f32
	for i := 0; i < len(cells); {
		cell := cells[i]
		if cell.start == head && cell.kind != .Preedit {caret(caret_h)}
		selected := cell.start >= lo && cell.start < hi && cell.kind != .Preedit
		j := i + 1
		if cell.kind == .Preedit {
			for j < len(cells) && cells[j].kind == .Preedit {j += 1}
		} else if cell.kind == .Text {
			for j < len(cells) && cells[j].kind == .Text &&
			    (cells[j].start >= lo && cells[j].start < hi) == selected &&
			    cells[j].start != head {j += 1}
		}
		last := cells[j - 1]
		value := text[cell.start:last.end]
		if cell.kind == .Preedit {value = preedit[cell.pre_start:last.pre_end]}
		if layout.masked {value = strings.repeat("*", j - i, context.temp_allocator)}
		id := nendo.id_local("EditorRun", u32(i))
		if selected && cell.start == lo {id = selection}
		if nendo.box(id)(
		{width = nendo.fixed(last.right - left), color = selected ? ACCENT : {}, align = {y = .Center}},
		) {
			ink := selected ? ON_ACCENT : cell.kind == .Preedit ? ACCENT : TEXT
			if cell.kind == .Chip || cell.kind == .Emoji {
				render_segs(0xE00000 + u32(cell.start), inline_segs(value)[:], layout.size, ink, layout.tile)
			} else {
				nendo.text(value, {font = FONT_BODY, size = layout.size, color = ink, wrap = .None})
			}
		}
		i, left = j, last.right
	}
	if head == layout.lines[row][1] {caret(caret_h)}
}

@(private)
editor_caret_row :: proc(layout: ^Editor_Layout, head: int) -> int {
	// A soft break belongs to the upper line unless preedit wrapped down.
	for line, i in layout.lines {
		if head > line[1] {continue}
		if head == line[1] && i + 1 < len(layout.lines) {
			next := editor_row(layout, i + 1)
			if len(next) > 0 && next[0].kind == .Preedit {continue}
		}
		return i
	}
	return len(layout.lines) - 1
}

@(private)
draft_fits :: proc(ui: ^Ui_State, buf: ^[dynamic]u8, active: bool, width, available: f32) -> bool {
	_, _, head := field_sel(ui, buf)
	preedit := active ? rl.Preedit() : ""
	layout := compose_layout(string(buf[:]), width, head = head, preedit = preedit)
	return len(layout.lines) == 1 && (len(layout.cells) == 0 || layout.cells[len(layout.cells) - 1].right <= available)
}

@(private)
paint_draft :: proc(
	ui: ^Ui_State, buf: ^[dynamic]u8, active: bool, placeholder: string,
	hint: nendo.Color, width: f32, mode: Wrap_Mode,
) {
	text := string(buf[:])
	lo, hi, head := field_sel(ui, buf)
	if !active {head = -1}
	preedit := active ? rl.Preedit() : ""
	layout := compose_layout(text, width, mode, head, preedit)
	row := editor_caret_row(layout, head)
	compose_view.row = u32(row)
	for _, i in layout.lines {
		if nendo.box(nendo.id("ComposeLine", u32(i)))(
		{height = nendo.fit(min = 20), align = {y = .Center}},
		) {
			editor_paint(layout, i, text, preedit, lo, hi, i == row ? head : -1,
			             nendo.id("ComposeSel", u32(i)), f32(layout.size) + 2)
			if text == "" && preedit == "" {
				nendo.text(placeholder, {font = FONT_BODY, size = layout.size, color = hint, wrap = .None})
			}
		}
	}
}
