package main

import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:strconv"
import "core:strings"

import "nendo"
import rl "sdlrl"

@(private = "file")
PATCH_FONT_SIZE :: u16(11)
@(private = "file")
PATCH_LINE_PAD :: u16(2)

@(private)
Nev_Patch_Line :: struct {
	text: string, // borrows card.content, never interpreted as Markdown
	mark: u8, // '+', '-', '@' (hunk), 'd' (file), or context
	rows: [2]int,
}

@(private)
Nev_Patch :: struct {
	repository:            string, // owned repository identifier
	series:                string, // owned mail patch/revision marker
	description:           string, // borrows card.content
	lines:                 [dynamic]Nev_Patch_Line,
	rows:                  [dynamic][2]int,
	offsets:               [dynamic]f32,
	complete:              int,
	plan:                  Mono_Plan,
	files, added, removed: int,
}

// Hunk ranges distinguish file headers and signatures from changed lines,
// including added lines that themselves start with "++".
@(private = "file")
nev_patch_range :: proc(value: string) -> int {
	comma := strings.index_byte(value, ',')
	if comma < 0 {return 1}
	n, valid := strconv.parse_int(value[comma + 1:])
	return valid ? max(n, 0) : 0
}

@(private)
nev_patch_parse :: proc(card: ^Nev_Card, ev: json.Object) {
	p := &card.patch
	tags, _ := ev["tags"].(json.Array)
	for tag in tags {
		values, ok := tag.(json.Array)
		if !ok || len(values) < 2 {continue}
		name, _ := values[0].(json.String)
		value, valid := values[1].(json.String)
		if name != "a" ||
		   !valid ||
		   len(p.repository) > 0 ||
		   !strings.has_prefix(value, "30617:") {continue}
		if len(value) <= 71 || value[70] != ':' {continue}
		pubkey: [32]u8
		_, decoded := hex.decode_into_buffer(transmute([]u8)value[6:70], pubkey[:])
		if decoded {p.repository = strings.clone(value[71:])}
	}
	body := card.content
	// format-patch folds mail headers with a leading space or tab.
	header_end := strings.index(body, "\n\n")
	separator := 2
	if crlf := strings.index(body, "\r\n\r\n");
	   crlf >= 0 && (header_end < 0 || crlf < header_end) {header_end, separator = crlf, 4}
	title := strings.builder_make(context.temp_allocator)
	if header_end >= 0 {
		headers := body[:header_end]
		fold := false
		for line in strings.split_lines_iterator(&headers) {
			if strings.has_prefix(line, "Subject: ") {
				strings.write_string(&title, strings.trim_space(line[9:]))
				fold = true
			} else if fold && (strings.has_prefix(line, " ") || strings.has_prefix(line, "\t")) {
				strings.write_string(&title, " ")
				strings.write_string(&title, strings.trim_space(line))
			} else {fold = false}
		}
		if len(strings.to_string(title)) > 0 {body = body[header_end + separator:]}
	}
	subject := strings.to_string(title)
	if strings.has_prefix(subject, "[PATCH") {
		if end := strings.index_byte(subject, ']'); end >= 0 {
			p.series = strings.clone(strings.trim_space(subject[6:end]))
			subject = strings.trim_space(subject[end + 1:])
		}
	}
	card.subject = strings.clone(subject)
	diff_at := strings.has_prefix(body, "diff --git ") ? 0 : strings.index(body, "\ndiff --git ")
	if diff_at > 0 {diff_at += 1}
	p.description = diff_at >= 0 ? body[:diff_at] : body
	if divider := strings.index(p.description, "\n---\n");
	   divider >= 0 {p.description = p.description[:divider]}
	if divider := strings.index(p.description, "\r\n---\r\n");
	   divider >= 0 {p.description = p.description[:divider]}
	p.description = strings.trim_space(p.description)
	if diff_at < 0 {return} 	// Cover letters have prose and a diffstat, but no diff.
	diff := body[diff_at:]
	old, fresh := 0, 0
	for source in strings.split_lines_iterator(&diff) {
		line := source
		mark := u8(0)
		if strings.has_prefix(line, "diff --git ") {
			p.files += 1
			old, fresh, mark = 0, 0, 'd'
			if path := strings.last_index(line, " b/"); path >= 0 {line = line[path + 3:]}
		} else if strings.has_prefix(line, "@@ ") {
			ranges := line[3:]
			left_end := strings.index_byte(ranges, ' ')
			if left_end >= 0 {
				left := ranges[:left_end]
				ranges = ranges[left_end + 1:]
				if right_end := strings.index_byte(ranges, ' ');
				   right_end >=
				   0 {old, fresh = nev_patch_range(left), nev_patch_range(ranges[:right_end])}
			}
			mark = '@'
		} else if old > 0 || fresh > 0 {
			if strings.has_prefix(line, "+") && fresh > 0 {p.added += 1; fresh -= 1; mark = '+'}
			if strings.has_prefix(line, "-") && old > 0 {p.removed += 1; old -= 1; mark = '-'}
			if strings.has_prefix(line, " ") {old = max(old - 1, 0); fresh = max(fresh - 1, 0)}
		} else if line == "-- " {break
		} else if strings.has_prefix(line, "index ") ||
		   strings.has_prefix(line, "--- ") ||
		   strings.has_prefix(line, "+++ ") {continue}
		append(&p.lines, Nev_Patch_Line{text = line, mark = mark})
	}
}

@(private = "file")
nev_patch_plan :: proc(p: ^Nev_Patch, width: f32, limit: int) {
	plan := mono_plan(width, limit)
	if p.plan == plan {return}
	p.plan = plan
	p.complete = 0
	clear(&p.rows)
	clear(&p.offsets)
	append(&p.offsets, 0)
	row_height := f32(PATCH_FONT_SIZE) * rl.TextScale
	cell := rl.MeasureTextLine(FONT_MONO, PATCH_FONT_SIZE, "0", 0).x
	for &line in p.lines {
		if len(p.rows) >= limit {break}
		first, at := len(p.rows), 0
		for {
			cut := mono_break(line.text, at, width, cell, PATCH_FONT_SIZE, false)
			append(&p.rows, [2]int{at, cut})
			at = cut
			if at == len(line.text) || len(p.rows) >= limit {break}
		}
		line.rows = {first, len(p.rows)}
		height := f32(len(p.rows) - first) * row_height + 2 * f32(PATCH_LINE_PAD)
		append(&p.offsets, p.offsets[len(p.offsets) - 1] + height)
		if at == len(line.text) {p.complete += 1}
	}
}

@(private)
nev_patch_card :: proc(id: u32, key: string, card: Nev_Card, width: f32) {
	p := card.patch
	base := 0x2c000000 + id * 64
	if len(card.subject) == 0 {body_text(base, tr("Untitled patch"), 20, TEXT, wrap_w = width)}
	if len(p.repository) >
	   0 {body_text(base + 1, p.repository, 12, ACCENT, wrap_w = width, max_lines = 2)}
	if len(p.series) >
	   0 {body_text(base + 4, p.series, 11, TEXT_LO, wrap_w = width, max_lines = 1)}
	if p.files > 0 {
		if nendo.box(nendo.id("NevPatchStats", id))(
		{gap = 12, direction = width < 180 ? .Column : .Row},
		) {
			nendo.text(
				fmt.tprintf(tr(p.files == 1 ? N_("%d file") : N_("%d files")), p.files),
				{font = FONT_BODY, size = 12, color = TEXT_DIM},
			)
			nendo.text(
				fmt.tprintf("+%d", p.added),
				{font = FONT_MONO, size = 12, color = ACCENT_DIM},
			)
			nendo.text(
				fmt.tprintf("-%d", p.removed),
				{font = FONT_MONO, size = 12, color = DANGER},
			)
		}
	}
	limit := card.excerpt.expanded ? max(int) : message_line_limit()
	description_lines := 0
	if len(p.description) >
	   0 {description_lines = body_text(base + 2, p.description, 13, TEXT_DIM, wrap_w = width, max_lines = limit)}
	complete := 0
	if len(p.lines) > 0 {
		patch := &(&nev_cards[key]).patch
		nev_patch_plan(patch, max(width - 28, 1), limit)
		complete = patch.complete
		if nendo.box(nendo.id("NevPatchDiff", id))(
		{
			direction = .Column,
			width = nendo.fixed(width),
			padding = nendo.pad(10),
			color = CODE_PLATE,
			radius = rr(7),
		},
		) {
			row_height := f32(PATCH_FONT_SIZE) * rl.TextScale
			lines := nendo.virtual_rows(nendo.id("NevPatchLines", id), patch.offsets[:], gap = 3)
			for index in lines.first ..< lines.end {
				line := patch.lines[index]
				color :=
					line.mark == '+' ? ACCENT_DIM : (line.mark == '-' ? DANGER : (line.mark == '@' || line.mark == 'd' ? ACCENT : TEXT_LO))
				if nendo.box(nendo.id_local("NevPatchLine", u32(index)))(
				{
					direction = .Column,
					width = nendo.grow(),
					height = nendo.fixed(patch.offsets[index + 1] - patch.offsets[index]),
					padding = {left = 4, right = 4, top = PATCH_LINE_PAD, bottom = PATCH_LINE_PAD},
					color = line.mark == '+' ? fade(ACCENT_DIM, 0.08) : (line.mark == '-' ? fade(DANGER, 0.08) : nendo.Color{}),
				},
				) {
					parts := patch.rows[line.rows[0]:line.rows[1]]
					rows := nendo.virtual_rows(
						nendo.id_local("NevPatchRows"),
						len(parts),
						row_height,
					)
					for i in rows.first ..< rows.end {
						if nendo.box(nendo.id_local("NevPatchRow", u32(i)))(
						{width = nendo.grow(), height = nendo.fixed(row_height)},
						) {
							nendo.text(
								line.text[parts[i][0]:parts[i][1]],
								{
									font = FONT_MONO,
									size = PATCH_FONT_SIZE,
									color = color,
									wrap = .None,
								},
							)
						}
					}
				}
			}
		}
	}
	if message_line_limit() != max(int) &&
	   (complete < len(p.lines) ||
			   description_lines >= message_line_limit() ||
			   card.excerpt.expanded) {
		if nendo.box(nendo.id("NevMore", id))(
		{padding = {top = 4, bottom = 4}, color = hovered() ? HOVER : {}},
		) {
			if hovered() {nev_more_hover, nev_more_id = key, base + 2}
			nendo.text(
				card.excerpt.expanded ? tr("Show less") : tr("Read more"),
				{font = FONT_BODY, size = 12, color = ACCENT},
			)
		}
	}
}
