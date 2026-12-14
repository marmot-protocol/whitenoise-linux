package main

import "core:strings"
import "core:text/edit"
import "core:unicode"
import "core:unicode/utf8"

import "nendo"
import rl "sdlrl"

key_hit :: proc(k: rl.KeyboardKey) -> bool {
	return rl.IsKeyPressed(k) || rl.IsKeyPressedRepeat(k)
}

// ── Text editing (core:text/edit over the shared ed state) ─────────

ctrl_down :: proc() -> bool {
	return rl.IsKeyDown(.LEFT_CONTROL) || rl.IsKeyDown(.RIGHT_CONTROL)
}

// The modifier for clipboard, select-all and undo shortcuts: Cmd on
// macOS, where Ctrl+C/V mean nothing to the user, Ctrl elsewhere. Ctrl
// still works on macOS too. Word motion stays on ctrl_down.
shortcut_down :: proc() -> bool {
	when ODIN_OS == .Darwin {
		return ctrl_down() || rl.IsKeyDown(.LEFT_SUPER) || rl.IsKeyDown(.RIGHT_SUPER)
	} else {
		return ctrl_down()
	}
}

shift_down :: proc() -> bool {
	return rl.IsKeyDown(.LEFT_SHIFT) || rl.IsKeyDown(.RIGHT_SHIFT)
}

// Tab / Shift+Tab this frame as a field step: +1, -1, or 0. Ctrl+Tab
// is not a field step; it cycles chats (main.odin).
tab_step :: proc() -> int {
	if !key_hit(.TAB) || ctrl_down() {
		return 0
	}
	return shift_down() ? -1 : 1
}

// Moves `at` one field along a form's Tab order, wrapping at both ends:
// {.Name, .About} with .About focused, Tab lands on .Name. A focus
// outside `order` is left alone. Returns the new position in `order`.
tab_focus :: proc(order: []$T, at: ^T) -> (index: int, moved: bool) {
	step := tab_step()
	if step == 0 {
		return 0, false
	}
	for field, i in order {
		if field == at^ {
			index = (i + step + len(order)) %% len(order)
			at^ = order[index]
			return index, true
		}
	}
	return 0, false
}

// Keyboard focus on a button or switch, as its nendo id string. Ids are
// string literals, so this never dangles. "" means no control has it;
// a mouse press clears it (build_layout), the way the pointer takes
// over from the keyboard.
kb_focus: string

Control_Key :: enum {
	None,
	Moved, // Tab or Shift+Tab moved kb_focus
	Pressed, // Space or Enter pressed the control kb_focus names
}

// Keyboard walk over one surface's controls, listed in visual order.
// Tab enters at the first control (Shift+Tab at the last) and wraps;
// Space or Enter presses the focused one. The caller runs the press
// exactly as it runs a click on that id.
control_keys :: proc(order: []string) -> Control_Key {
	if len(order) == 0 {
		return .None
	}
	if step := tab_step(); step != 0 {
		at := step > 0 ? -1 : len(order) // outside: step onto an end
		for id, i in order {
			if id == kb_focus {
				at = i
			}
		}
		kb_focus = order[(at + step + len(order)) %% len(order)]
		return .Moved
	}
	if !rl.IsKeyPressed(.SPACE) && !rl.IsKeyPressed(.ENTER) {
		return .None
	}
	for id in order {
		if id == kb_focus {
			return .Pressed
		}
	}
	return .None
}

// The ring a keyboard-focused control wears. 2px so it reads apart from
// a hairline border; the caller picks a color that contrasts with the
// fill (ACCENT on a plain control, TEXT on an accent one).
kb_ring :: proc(color: nendo.Color) -> nendo.Border {
	return {color = color, width = {2, 2, 2, 2, 0}}
}

@(private)
publication_view :: proc(container: nendo.Id) -> nendo.Rect {
	box := nendo.element(container).rect
	x, y := max(0, box.x), max(0, box.y)
	w := min(box.x + box.width, f32(rl.GetScreenWidth()) / UI_ZOOM) - x
	h := min(box.y + box.height, f32(rl.GetScreenHeight()) / UI_ZOOM) - y
	return {x, y, max(0, w), max(0, h)}
}

@(private)
fully_in_scroll_view :: proc(container, item: nendo.Id) -> bool {
	view := publication_view(container)
	box := nendo.element(item)
	return(
		box.found &&
		box.rect.height > 0 &&
		box.rect.x >= view.x - 0.5 &&
		box.rect.y >= view.y - 0.5 &&
		box.rect.x + box.rect.width <= view.x + view.width + 0.5 &&
		box.rect.y + box.rect.height <= view.y + view.height + 0.5 \
	)
}

// Scrolls `container` the least distance that shows all of `field`, so a
// box focused from the keyboard is never below the fold. Reads last
// frame's layout.
scroll_into_view :: proc(container, field: nendo.Id) {
	scroll := nendo.scroll(container)
	if !scroll.found {
		return
	}
	view := nendo.element(container).rect
	box := nendo.element(field).rect
	if box.y < view.y {
		scroll.position.y += view.y - box.y
	}
	if box.y + box.height > view.y + view.height {
		scroll.position.y -= box.y + box.height - view.y - view.height
	}
}

@(private)
reveal_publication :: proc(ui: ^Ui_State, container, item: nendo.Id) {
	view := publication_view(container)
	box := nendo.element(item).rect
	if box.height > view.height || box.x + box.width > view.x + view.width {
		toast(ui, tr("Zoom out or enlarge the window to review what will be public."))
		return
	}
	if scroll := nendo.scroll(container); scroll.found {
		top, bottom := box.y - view.y, box.y + box.height - view.y - view.height
		scroll.position.y -= clamp(0, bottom, top)
	}
}

// Reveal a content range without requiring a mounted row.
@(private)
reveal_scroll_span :: proc(view: nendo.Scroll_Data, top, height: f32) -> bool {
	bottom := max(0, top - max(0, view.viewport.height - height))
	offset := min(
		clamp(-view.position.y, bottom, top),
		max(0, view.content.height - view.viewport.height),
	)
	if abs(offset + view.clip.offset.y) < 0.01 {return false}
	view.position.y = -offset
	return true
}

// Clipboard hooks for core:text/edit. Paste strips control characters
// but keeps newlines, matching the old Ctrl+V path.
clip_set :: proc(_: rawptr, text: string) -> (ok: bool) {
	rl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
	return true
}

clip_get :: proc(_: rawptr) -> (text: string, ok: bool) {
	clip := rl.GetClipboardText()
	if clip == nil {
		return "", false
	}
	return clean_paste(string(clip)), true
}

clean_paste :: proc(raw: string) -> string {
	cleaned := strings.builder_make(context.temp_allocator)
	for r in raw {
		if r >= 32 || r == '\n' {
			strings.write_rune(&cleaned, r)
		}
	}
	return strings.to_string(cleaned)
}

// Snap a byte offset back onto a UTF-8 rune boundary.
rune_snap :: proc(text: string, pos: int) -> int {
	p := clamp(pos, 0, len(text))
	for p > 0 && p < len(text) && text[p] >= 0x80 && text[p] < 0xc0 {
		p -= 1
	}
	return p
}

// Byte offset of the grapheme-cluster boundary before/after pos.
// core:text/edit's own grapheme mode (translate_by_grapheme) subtracts
// the monospace-cell width (2 for CJK) instead of the byte width and
// corrupts the text (寝る + backspace left "寝" plus a stray byte), so
// boundaries come from the grapheme iterator's byte_index instead.
prev_grapheme :: proc(text: string, pos: int) -> int {
	p := rune_snap(text, pos)
	if p == 0 {
		return 0
	}
	it := utf8.decode_grapheme_iterator_make(text[:p])
	last := 0
	for {
		_, g, ok := rl.grapheme_iterate(&it)
		if !ok {
			break
		}
		last = g.byte_index
	}
	return last
}

next_grapheme :: proc(text: string, pos: int) -> int {
	p := rune_snap(text, pos)
	if p >= len(text) {
		return len(text)
	}
	it := utf8.decode_grapheme_iterator_make(text[p:])
	_, _, ok := rl.grapheme_iterate(&it)
	if !ok {
		return len(text)
	}
	_, second, ok2 := rl.grapheme_iterate(&it)
	return ok2 ? p + second.byte_index : len(text)
}

// Point the shared edit state at buf (wrapping it as ed_view) so the
// core:text/edit ops can run; ed_end writes the buffer back. Switching
// fields moves the caret to the end and drops the old undo history.
ed_begin :: proc(ui: ^Ui_State, buf: ^[dynamic]u8) {
	if ui.ed_target != buf {
		ui.ed_target = buf
		n := len(buf)
		ui.ed.selection = {n, n}
		edit.undo_clear(&ui.ed, &ui.ed.undo)
		edit.undo_clear(&ui.ed, &ui.ed.redo)
	}
	ui.ed_view.buf = buf^
	ui.ed.builder = &ui.ed_view
	// Owners clear()/append() buffers directly; re-clamp on entry.
	ui.ed.selection[0] = rune_snap(string(buf[:]), ui.ed.selection[0])
	ui.ed.selection[1] = rune_snap(string(buf[:]), ui.ed.selection[1])
	edit.update_time(&ui.ed)
}

ed_end :: proc(ui: ^Ui_State, buf: ^[dynamic]u8) {
	buf^ = ui.ed_view.buf
	ui.ed.builder = nil
	ui.ed_view.buf = {}
	if buf == &ui.compose {quick_react_sync(ui)}
}

// Insert at the caret (replacing any selection), retargeting to buf.
ed_insert :: proc(ui: ^Ui_State, buf: ^[dynamic]u8, text: string) {
	ed_begin(ui, buf)
	edit.input_text(&ui.ed, text)
	ed_end(ui, buf)
}

// Replace buf's content and put the caret at the end.
ed_set :: proc(ui: ^Ui_State, buf: ^[dynamic]u8, text: string) {
	clear(buf)
	append(buf, text)
	if ui.ed_target == buf {
		n := len(buf)
		ui.ed.selection = {n, n}
	}
	if buf == &ui.compose {quick_react_new_route(ui)}
}

// Sorted selection plus caret head for rendering buf. A field that
// isn't the edit target has no live caret: everything sits at the end.
field_sel :: proc(ui: ^Ui_State, buf: ^[dynamic]u8) -> (lo, hi, head: int) {
	n := len(buf)
	if ui.ed_target != buf {
		return n, n, n
	}
	text := string(buf[:])
	a := rune_snap(text, ui.ed.selection[0])
	b := rune_snap(text, ui.ed.selection[1])
	return min(a, b), max(a, b), a
}

// Physical Home/End bounds and visual Up/Down targets. Single-line
// fields treat the whole buffer as one line.
set_lines :: proc(ed: ^edit.State, multiline: bool, mode: Wrap_Mode = .Compose) {
	text := string(ed.builder.buf[:])
	head := clamp(ed.selection[0], 0, len(text))

	ed.line_start, ed.line_end = 0, len(text)
	ed.up_index = head
	ed.down_index = head
	if !multiline {
		return
	}
	ed.line_start = strings.last_index_byte(text[:head], '\n') + 1
	if nl := strings.index_byte(text[head:], '\n'); nl >= 0 {ed.line_end = head + nl}

	// Match the rendered rows and horizontal position, including emoji.
	// A shared wrap boundary belongs to the upper row, as in chat_pane.
	lines := compose_lines(text, mode = mode)
	for line, i in lines {
		if head > line[1] {continue}
		prefix := text[line[0]:head]
		x :=
			mode == .Plain ? rl.MeasureTextLine(FONT_BODY, BODY_FS, prefix, 0).x : compose_width(prefix)
		if i > 0 {
			prev := lines[i - 1]
			ed.up_index = prev[0] + hit_compose_line(text[prev[0]:prev[1]], x, mode)
		}
		if i + 1 < len(lines) {
			next := lines[i + 1]
			ed.down_index = next[0] + hit_compose_line(text[next[0]:next[1]], x, mode)
		}
		break
	}
}

// Full keyboard editing for the focused field: typed runes and IME
// commits insert at the caret; selection (Shift), word ops (Ctrl),
// clipboard (Ctrl+C/X/V, Shift+Insert), undo/redo (Ctrl+Z/Y), and
// Select All (Ctrl+A). Backspace/Delete and Left/Right are
// grapheme-aware. The masked login field never copies out.
// A text field took keystrokes this frame, so platform text input (and
// with it a phone's on-screen keyboard) should be on. Every field
// routes through edit_text, so this is the whole signal; the frame loop
// applies it and clears it.
text_field_live: bool

@(private)
compose_keyboard: bool

@(private)
touch_field: nendo.Id

@(private)
menu_press: nendo.Id

@(private)
menu_press_mark :: proc(id: nendo.Id) {
	if mouse_pressed() && nendo.pointer_over(id) {menu_press = id}
}

// A menu drag or a release over another row is not an action.
@(private)
menu_keep :: proc(container: nendo.Id) -> bool {
	if menu_press.id != 0 {return !nendo.pointer_over(menu_press)}
	return nendo.pointer_over(container)
}

edit_text :: proc(ui: ^Ui_State, buf: ^[dynamic]u8, multiline := false) -> (typed_len: int) {
	composer := buf == &ui.compose || buf == &ui.poll_question
	text_field_live = !tap_size() || !composer || compose_keyboard
	ed_begin(ui, buf)
	defer ed_end(ui, buf)
	ed := &ui.ed
	prev_sel := ed.selection
	prev_len := len(buf)
	prev_edit := ed.last_edit_time
	prev_undo, prev_redo := len(ed.undo), len(ed.redo)

	typed_len = -1
	for ch := rl.GetCharPressed(); ch != 0; ch = rl.GetCharPressed() {
		if ch < 32 {
			continue
		}
		if ch == ' ' && buf == &ui.compose {
			emoticon_swap(ed)
		}
		edit.input_rune(ed, ch)
		typed_len = len(ed.builder.buf)
	}

	ctrl := ctrl_down()
	cmd := shortcut_down()
	shift := shift_down()
	masked :=
		buf == &ui.login_input ||
		buf == &ui.export_pw ||
		buf == &ui.backup_pw ||
		buf == &ui.socks5_password ||
		buf == &gate_pw ||
		buf == &gate_pw2 ||
		vault_pw_field(ui, buf)
	private_note := buf == &ui.contact_edit.note
	set_lines(ed, multiline, private_note ? .Plain : .Compose)
	// Composer chips are one caret step (mentions.odin).
	prev_step := multiline && !private_note ? compose_prev : prev_grapheme
	next_step := multiline && !private_note ? compose_next : next_grapheme

	if key_hit(.BACKSPACE) {
		switch {
		case ctrl:
			edit.perform_command(ed, .Delete_Word_Left)
		case edit.has_selection(ed):
			edit.selection_delete(ed)
		case:
			pos := ed.selection[0]
			lo := prev_step(string(ed.builder.buf[:]), pos)
			if lo < pos {
				edit.remove(ed, lo, pos)
				ed.selection = {lo, lo}
			}
		}
	}
	if key_hit(.DELETE) && !(shift && !ctrl) { 	// Shift+Delete is cut below
		switch {
		case ctrl:
			edit.perform_command(ed, .Delete_Word_Right)
		case edit.has_selection(ed):
			edit.selection_delete(ed)
		case:
			pos := ed.selection[0]
			hi := next_step(string(ed.builder.buf[:]), pos)
			if hi > pos {
				edit.remove(ed, pos, hi)
			}
		}
	}
	if key_hit(.LEFT) {
		switch {
		case ctrl && shift:
			edit.perform_command(ed, .Select_Word_Left)
		case ctrl:
			edit.perform_command(ed, .Word_Left)
		case shift:
			ed.selection[0] = prev_step(string(ed.builder.buf[:]), ed.selection[0])
		case edit.has_selection(ed):
			lo, _ := edit.sorted_selection(ed)
			ed.selection = {lo, lo}
		case:
			pos := prev_step(string(ed.builder.buf[:]), ed.selection[0])
			ed.selection = {pos, pos}
		}
	}
	if key_hit(.RIGHT) {
		switch {
		case ctrl && shift:
			edit.perform_command(ed, .Select_Word_Right)
		case ctrl:
			edit.perform_command(ed, .Word_Right)
		case shift:
			ed.selection[0] = next_step(string(ed.builder.buf[:]), ed.selection[0])
		case edit.has_selection(ed):
			_, hi := edit.sorted_selection(ed)
			ed.selection = {hi, hi}
		case:
			pos := next_step(string(ed.builder.buf[:]), ed.selection[0])
			ed.selection = {pos, pos}
		}
	}
	inbox_arrow := buf == &ui.compose && ctrl && shift
	slash_arrow := buf == &ui.compose && !cmd && !shift && slash_open(ui)
	if multiline && !inbox_arrow && !slash_arrow && key_hit(.UP) {
		edit.perform_command(ed, shift ? edit.Command.Select_Up : .Up)
	}
	if multiline && !inbox_arrow && !slash_arrow && key_hit(.DOWN) {
		edit.perform_command(ed, shift ? edit.Command.Select_Down : .Down)
	}
	home, end := rl.IsKeyPressed(.HOME), rl.IsKeyPressed(.END)
	if home {
		cmd :=
			ctrl ? (shift ? edit.Command.Select_Start : .Start) : (shift ? edit.Command.Select_Line_Start : .Line_Start)
		edit.perform_command(ed, cmd)
	}
	if end {
		cmd :=
			ctrl ? (shift ? edit.Command.Select_End : .End) : (shift ? edit.Command.Select_Line_End : .Line_End)
		edit.perform_command(ed, cmd)
	}
	draft_edge := buf == &ui.compose && ctrl && (home || end)
	if draft_edge {compose_reveal_caret()}

	if cmd && rl.IsKeyPressed(.A) {
		edit.perform_command(ed, .Select_All)
	}
	if !masked && ((cmd && rl.IsKeyPressed(.C)) || (ctrl && rl.IsKeyPressed(.INSERT))) {
		edit.perform_command(ed, .Copy)
	}
	if !masked && ((cmd && key_hit(.X)) || (shift && !ctrl && key_hit(.DELETE))) {
		edit.perform_command(ed, .Cut)
	}
	if (cmd && key_hit(.V)) || (shift && key_hit(.INSERT)) {
		// Stage files and images before falling back to text at the caret.
		if buf != &ui.compose || !paste_clipboard_files(ui) {
			edit.perform_command(ed, .Paste)
		}
	}
	if cmd && !shift && key_hit(.Z) {
		edit.perform_command(ed, .Undo)
	}
	if cmd && (key_hit(.Y) || (shift && key_hit(.Z))) {
		edit.perform_command(ed, .Redo)
	}

	// ed_view is the live buffer; buf only gets it back in ed_end.
	if draft_edge || ed.selection != prev_sel || len(ui.ed_view.buf) != prev_len {
		caret_wake()
	}
	if ui.focus in SOCKS5_FIELDS &&
	   (ed.last_edit_time != prev_edit || len(ed.undo) != prev_undo || len(ed.redo) != prev_redo) {
		ui.socks5_saved = false
	}

	// Select-to-copy, the Linux primary selection.
	if !masked && !private_note && ed.selection != prev_sel && edit.has_selection(ed) {
		rl.SetPrimaryText(
			strings.clone_to_cstring(edit.current_selected_text(ed), context.temp_allocator),
		)
	}
	return
}

// ── Mouse: click-to-caret, drag selection, middle-click paste ───────

// Buffer currently being drag-selected and the box its press landed in.
// The frame loop clears both one frame after the release, so that
// release's handlers still see the drag (mouse_released).
text_drag: rawptr
text_drag_box: nendo.Id

@(private = "file")
text_drag_sentence: [2]int

// Punctuation-based boundaries keep URLs/decimals intact and include
// closing quotes. ponytail: abbreviations need a language-aware segmenter.
@(private)
sentence_bounds :: proc(text: string, at: int) -> (lo, hi: int) {
	at := clamp(at, 0, len(text))
	start := 0
	hi = len(text)
	for i := 0; i < len(text); {
		if end, _, ok := url_at(text, i); ok {i = end; continue}
		r, n := utf8.decode_rune_in_string(text[i:])
		i += n
		if !strings.contains_rune(".!?。！？\n", r) {continue}
		if r == '.' && i < len(text) {
			next, _ := utf8.decode_rune_in_string(text[i:])
			if !unicode.is_space(next) &&
			   !strings.contains_rune(".!?\"'”’)]}", next) {continue}
		}
		for i < len(text) && r != '\n' {
			next, size := utf8.decode_rune_in_string(text[i:])
			if !strings.contains_rune(".!?。！？\"'”’)]}", next) {break}
			i += size
		}
		end := i
		for i < len(text) {
			next, size := utf8.decode_rune_in_string(text[i:])
			if !unicode.is_space(next) {break}
			i += size
		}
		if at < i || i == len(text) {hi = end; break}
		start = i
	}
	part := strings.trim_left_space(text[start:hi])
	lo = hi - len(part)
	hi = lo + len(strings.trim_right_space(part))
	return
}

@(private = "file")
drag_text_selection :: proc(ed: ^edit.State, text: string, hit: int) {
	if text_drag_sentence[1] <= text_drag_sentence[0] {ed.selection[0] = hit; return}
	lo, hi := sentence_bounds(text, hit)
	if lo < text_drag_sentence[0] {
		ed.selection = {lo, text_drag_sentence[1]}
	} else {
		ed.selection = {hi, text_drag_sentence[0]}
	}
}

// Byte offset nearest to x; body lines supply their emoji tile size.
hit_plain :: proc(
	text: string,
	x: f32,
	font_size: u16,
	tile_px: f32 = 0,
	fonts: string = "",
	mode := Wrap_Mode.Text,
	labels: []Wrap_Label = nil,
	offset: int = 0,
) -> int {
	labels := labels
	pen: f32 = 0
	previous_emoji := false
	base := 0
	it := utf8.decode_grapheme_iterator_make(text)
	for cluster, grapheme in rl.grapheme_iterate(&it) {
		i := base + grapheme.byte_index
		at := offset + i
		label, boundary := wrap_label_at(&labels, at)
		linked := label.start <= at && at < label.end
		literal := linked || text_literal(fonts, i)
		if tile_px > 0 && !literal {
			limit := at < label.start ? min(len(text), label.start - offset) : len(text)
			end, width := body_atom(text[:limit], i, font_size, mode)
			if end == 0 && text[i] == ':' {
				if sc_end, tex := shortcode_at(text[:limit], i); tex != nil {
					end = sc_end
					width, _ = emoji_tile_w(tex, tile_px)
				}
			}
			if end > i {
				if i > 0 {pen += 2}
				if x < pen + width / 2 {return i}
				if x < pen + width {return end}
				pen += width
				base, previous_emoji = end, true
				it = utf8.decode_grapheme_iterator_make(text[end:])
				continue
			}
		}
		adv := rl.MeasureTextLine(text_font(fonts, i), font_size, cluster, 0).x
		emoji := tile_px > 0 && !literal && text_emoji(cluster) != nil
		if emoji {adv = tile_px}
		if i > 0 && (emoji || previous_emoji || boundary) {pen += 2}
		if linked && (i == 0 || at == label.start) {pen += f32(label.inset)}
		if x < pen + adv / 2 {
			return i
		}
		pen += adv
		if linked && at + len(cluster) == label.end {pen += f32(label.inset)}
		previous_emoji = emoji
	}
	return len(text)
}

// Select the word around the caret (double-click).
select_word_at :: proc(ed: ^edit.State, at: int) {
	ed.selection = {at, at}
	word_end := edit.translate_position(ed, .Word_End)
	word_start := edit.translate_position(ed, .Word_Start)
	ed.selection = {word_end, word_start}
}

// Mouse interactions for one single-line field box: press focuses and
// places the caret (Shift extends, double-click selects the word,
// triple selects the sentence), drag extends the selection, middle-click pastes
// the primary selection. Returns true when a press landed in the box
// so the caller can set keyboard focus. Call every frame the field is
// visible; runs after layout, so nendo bounds are current.
field_mouse :: proc(
	ui: ^Ui_State,
	buf: ^[dynamic]u8,
	id_str: string,
	font_size: u16 = 13,
) -> bool {
	box := nendo.element(nendo.id(id_str))
	if !box.found {
		return false
	}
	text_box := nendo.element(nendo.id(id_str, 1))
	origin := text_box.found ? text_box.rect.x : box.rect.x
	mx := rl.GetMousePosition().x / UI_ZOOM
	hit := hit_plain(string(buf[:]), mx - origin, font_size)
	over := nendo.pointer_over(nendo.id(id_str))

	// A finger focuses on lift, so a swipe that starts on a field scrolls
	// the page instead of focusing it and raising the keyboard.
	touch := rl.TouchActive()
	if over && (touch ? mouse_released() : mouse_pressed()) {
		if touch {touch_field = nendo.id(id_str)}
		when ODIN_PLATFORM_SUBTARGET == .Android {rl.ReopenTextInput()}
		ed_begin(ui, buf)
		text_drag_sentence = {}
		switch {
		case rl.GetMouseClicks() >= 3:
			lo, hi := sentence_bounds(string(buf[:]), hit)
			ui.ed.selection = {hi, lo}
			text_drag_sentence = {lo, hi}
		case rl.GetMouseClicks() == 2:
			select_word_at(&ui.ed, hit)
		case shift_down():
			ui.ed.selection[0] = hit
		case:
			ui.ed.selection = {hit, hit}
		}
		ed_end(ui, buf)
		if !touch {
			text_drag = buf
			text_drag_box = nendo.id(id_str)
		}
		return true
	}
	if text_drag == buf && rl.IsMouseButtonDown(.LEFT) && ui.ed_target == buf {
		drag_text_selection(&ui.ed, string(buf[:]), hit)
	}
	if over && rl.IsMouseButtonPressed(.MIDDLE) {
		primary := rl.GetPrimaryText()
		ed_begin(ui, buf)
		ui.ed.selection = {hit, hit}
		if primary != nil {
			edit.input_text(&ui.ed, clean_paste(string(primary)))
		}
		ed_end(ui, buf)
		return true
	}
	return false
}

// Byte offset nearest to x in one composer line, mirroring the widths
// compose_line draws: mention chips whole, emoji graphemes as 18px
// tiles, text per glyph. A chip only yields its two edges.
hit_compose_line :: proc(line: string, x: f32, mode: Wrap_Mode = .Compose) -> int {
	if mode == .Plain {return hit_plain(line, x, BODY_FS)}
	pen: f32 = 0
	skip := 0
	it := utf8.decode_grapheme_iterator_make(line)
	for cluster, g in rl.grapheme_iterate(&it) {
		if g.byte_index < skip {continue}
		if end, width := compose_atom(line, g.byte_index); end > g.byte_index {
			if x < pen + width / 2 {
				return g.byte_index
			}
			pen += width
			skip = end
			continue
		}
		adv := rl.MeasureTextLine(FONT_BODY, BODY_FS, cluster, 0).x
		if text_emoji(cluster) != nil {adv = 18}
		if x < pen + adv / 2 {
			return g.byte_index
		}
		pen += adv
	}
	return len(line)
}

// Pen advance across a composer line prefix, with hit_compose_line's
// widths. Up/Down keep this x on the neighbouring line.
@(private = "file")
compose_width :: proc(line: string) -> f32 {
	pen: f32 = 0
	skip := 0
	it := utf8.decode_grapheme_iterator_make(line)
	for cluster, g in rl.grapheme_iterate(&it) {
		if g.byte_index < skip {continue}
		if end, width := compose_atom(line, g.byte_index); end > g.byte_index {
			pen += width
			skip = end
			continue
		}
		pen +=
			text_emoji(cluster) != nil ? 18 : rl.MeasureTextLine(FONT_BODY, BODY_FS, cluster, 0).x
	}
	return pen
}

// Composer mouse: press focuses and places the caret in the tapped
// line (Shift extends, double-click selects the word, triple the
// sentence), drag selects, middle-click pastes the primary selection.
compose_mouse :: proc(ui: ^Ui_State, buf: ^[dynamic]u8 = nil, focus: Focus = .Compose) {
	buf := buf
	if buf == nil {buf = &ui.compose}
	clip_id := nendo.id("ComposeClip").id
	if scroll_drag.container == clip_id ||
	   nendo.pointer_over(nendo.id("ScrollThumb", clip_id)) {return}
	box := nendo.element(nendo.id("ComposeBox"))
	if !box.found {
		return
	}
	over := nendo.pointer_over(nendo.id("ComposeClip"))
	touch := rl.TouchActive()
	left := over && (touch ? mouse_released() : mouse_pressed())
	middle := over && rl.IsMouseButtonPressed(.MIDDLE)
	dragging := !touch && text_drag == buf && rl.IsMouseButtonDown(.LEFT) && !left
	if !left && !middle && !dragging {
		return
	}

	m := rl.GetMousePosition()
	mx := m.x / UI_ZOOM
	my := m.y / UI_ZOOM
	text := string(buf[:])

	// The first line row whose bottom edge is under the pointer takes
	// the hit; past the last row the caret lands in the last line.
	mode := focus == .ContactNote ? Wrap_Mode.Plain : .Compose
	hit := len(text)
	for r, i in compose_lines(text, mode = mode) {
		row := nendo.element(nendo.id("ComposeLine", u32(i)))
		if !row.found || my < row.rect.y + row.rect.height || r[1] == len(text) {
			origin := row.found ? row.rect.x : box.rect.x
			hit = r[0] + hit_compose_line(text[r[0]:r[1]], mx - origin, mode)
			break
		}
	}

	switch {
	case left:
		compose_keyboard = true
		if rl.HasTouch() {touch_field = nendo.id("ComposeClip")}
		ui.focus = focus
		when ODIN_PLATFORM_SUBTARGET == .Android {rl.ReopenTextInput()}
		ed_begin(ui, buf)
		text_drag_sentence = {}
		switch {
		case rl.GetMouseClicks() >= 3:
			lo, hi := sentence_bounds(text, hit)
			ui.ed.selection = {hi, lo}
			text_drag_sentence = {lo, hi}
		case rl.GetMouseClicks() == 2:
			select_word_at(&ui.ed, hit)
		case shift_down():
			ui.ed.selection[0] = hit
		case:
			ui.ed.selection = {hit, hit}
		}
		ed_end(ui, buf)
		if !touch {
			text_drag = buf
			text_drag_box = nendo.id("ComposeClip") // not ComposeTools: no drag-to-send
		}
	case dragging:
		if ui.ed_target == buf {
			drag_text_selection(&ui.ed, text, hit)
		}
	case middle:
		ui.focus = focus
		primary := rl.GetPrimaryText()
		ed_begin(ui, buf)
		ui.ed.selection = {hit, hit}
		if primary != nil {
			edit.input_text(&ui.ed, clean_paste(string(primary)))
		}
		ed_end(ui, buf)
	}
}

// Test hook: WN_TEST_CLICK forces one synthetic release (position is
// injected into SetPointerState in the frame loop). The press fires
// two frames earlier so press-driven paths (field focus) see it too.
forced_release := false
forced_press := false

// The injected position, in raw pixels, for the paths that read the
// mouse directly instead of through nendo (the webxdc modal).
test_pointer: [2]f32
test_pointer_on := false

mouse_pressed :: proc() -> bool {
	return rl.IsMouseButtonPressed(.LEFT) || forced_press
}

// Test hook: WN_TEST_COMPOSE="N:text" fills the composer at frame N
// and forces the send branch, exercising the optimistic path.
test_send_now := false

// Data home dir (marmot root), shown on the Storage settings page.
data_home: string

// Session cache of decoded attachment textures by plaintext sha256;
// nil marks a failed download. Owns every message-row texture.
media_textures: map[string]^rl.Texture2D

// Full-size lightbox textures by the same key, freed when the lightbox
// closes; nil marks a failed load.
original_textures: map[string]^rl.Texture2D

// Plaintext byte size per blob key, learned whenever a download passes
// through (the imeta tag carries no size, so this is best-effort
// session knowledge).
blob_sizes: map[string]i64

// Same cache shape for parsed STL attachments; the views also carry
// their orbit state, so orientation survives timeline reloads.
stl_views: map[string]^Stl_View

// And for video embeds; playback position survives reloads because
// the mpv instance lives in the cached view.
video_views: map[Media_Key]^Video_View

// And for g-code extrusion previews (orbit + slider state persist).
gcode_views: map[string]^Gcode_View

// And for PDFs (current page persists).
pdf_views: map[string]^Pdf_View

// And for archives (the listing is parsed once).
arc_views: map[string]^Arc_View

// And for torrents (the metainfo is parsed once).
tor_views: map[string]^Tor_View

// And for webxdc apps (icon texture + manifest name).
xdc_views: map[string]^Xdc_View

// And for text/markdown and font specimens.
txt_views: map[string]^Txt_View
code_views: map[string]^Code_View
ttf_views: map[string]^Ttf_View

// And for NES cartridges (the ROM, so Play needs no fetch).
nes_views: map[string]^Nes_View

// Prefs pointer for free helpers (time/date formatting) that have no
// Ui_State parameter; set once in main.
g_prefs: ^Prefs

mouse_released :: proc() -> bool {
	if drag_moved {return false}
	// A release ending a scrollbar drag must not click what's under
	// the pointer; the drag clears one frame later in the main loop.
	// Nor may a text selection dragged out of its field: releasing a
	// drag over the emoji grid would otherwise pick an emoji.
	if text_drag != nil && !nendo.pointer_over(text_drag_box) {
		return false
	}
	return (rl.IsMouseButtonReleased(.LEFT) && scroll_drag.container == 0) || forced_release
}

// ── Long press ──────────────────────────────────────────────────────
//
// A finger has no second button, so a press held still in one place is
// the touch spelling of a right click. Ticked once a frame from the
// main loop; the handlers read the flag rather than the timer, so a
// frame that never reaches a given handler cannot lose the press.

LONG_PRESS_SECS :: f64(0.5)
LONG_PRESS_SLOP :: f32(8) // px of travel that turns a hold into a drag

Long_Press :: struct {
	at:    f64, // when the press landed
	x, y:  f32, // where it landed
	live:  bool, // still a candidate; cleared once it travels
	fired: bool, // one menu per press
}

@(private = "file")
lp: Long_Press

// True for the one frame a hold crosses the threshold.
long_pressed: bool

// The state machine, kept clear of rl so it can be stepped in a test.
lp_step :: proc(s: ^Long_Press, pressed, down: bool, now: f64, x, y: f32) -> bool {
	if pressed {
		s^ = {
			at   = now,
			x    = x,
			y    = y,
			live = true,
		}
		return false
	}
	if !down || s.fired || !s.live {
		return false
	}
	if abs(x - s.x) > LONG_PRESS_SLOP || abs(y - s.y) > LONG_PRESS_SLOP {
		s.live = false // moved: this press is a drag
		return false
	}
	if now - s.at < LONG_PRESS_SECS {
		return false
	}
	s.fired = true
	return true
}

long_press_tick :: proc() {
	// Touch only: it stands in for the right click a finger cannot do.
	// With a mouse the hold belongs to the reaction fan alone.
	long_pressed = false
	if video_bar_active() {
		lp = {}
		return
	}
	if !rl.TouchActive() {
		return
	}
	m := rl.GetMousePosition()
	long_pressed = lp_step(
		&lp,
		rl.IsMouseButtonPressed(.LEFT),
		rl.IsMouseButtonDown(.LEFT),
		rl.GetTime(),
		m.x,
		m.y,
	)
	if long_pressed {
		drag_moved = true // the release that follows is a gesture, not a click
	}
}

clicked :: proc(id_str: string) -> bool {
	return mouse_released() && nendo.pointer_over(nendo.id(id_str))
}

// The same for a row of chips sharing one id with an index.
clicked_indexed :: proc(id_str: string, index: u32) -> bool {
	return mouse_released() && nendo.pointer_over(nendo.id(id_str, index))
}

// Keyboard editing + click actions for the login pane. Runs after the
// frame's layout so PointerOver uses current bounds.
// Login/create run on the sign-in worker (workers.odin); the pane shows
// its progress card and swallows input until drain_auth lands.
