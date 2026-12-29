package main

import "core:strings"
import "nendo"
import rl "sdlrl"

@(private)
Settings_Destination :: struct {
	id, title, detail: string,
}

// No pack or device references survive compilation.
@(private)
Compiled_Navigation :: struct {
	leading:              bool,
	row, labels:          nendo.Box,
	title, detail, arrow: nendo.Text_Style,
	hover:                nendo.Color,
	focus:                nendo.Border,
}

@(private)
active_navigation: Compiled_Navigation

@(private)
compile_navigation :: proc(pack: ^Theme_Pack, slot: int, contrast: bool) -> Compiled_Navigation {
	metric :: proc(value, low, high, fallback: f32) -> f32 {
		return value >= low && value <= high ? value : fallback
	}
	title, detail := pack.text_hi, pack.text_mid
	if contrast {
		title = readable_ink(title, pack.bg, 7)
		detail = title
	}
	scale := metric(pack.r_scale, 0, 4, 1)
	style := Compiled_Navigation {
		leading = pack.nav_leading,
		row = {
			width = nendo.grow(),
			height = nendo.fit(min = 30),
			padding = nendo.pad(4),
			gap = u16(metric(pack.nav_gap, 0, 24, 10)),
			align = {y = .Center},
			radius = nendo.radius(scale * metric(pack.nav_radius, 0, 16, 5)),
		},
		labels = {width = nendo.grow(), direction = .Column, gap = 3},
		title = {font = FONT_TITLE, size = u16(metric(pack.nav_title, 10, 24, 13)), color = title},
		detail = {font = FONT_BODY, size = u16(metric(pack.nav_detail, 9, 20, 11)), color = detail},
		arrow = {font = FONT_TITLE, size = u16(metric(pack.nav_arrow, 12, 28, 18)), color = detail},
		hover = pack.hover,
		focus = kb_ring(pack.accent_base[slot], u16(max(pack.border_w, 1))),
	}
	if pack.nav_inset {style.row.color = pack.plate_inset}
	return style
}

@(private)
Prepared_Navigation :: struct {
	destination: Settings_Destination,
	style:       Compiled_Navigation,
}

@(private = "file")
NAV_ARROW :: "›"

// Only the display copy is wrapped. The caller retains the action and
// original labels; wrapped strings live until the frame ends.
@(private)
prepare_navigation :: proc(
	destination: Settings_Destination,
	style: Compiled_Navigation,
	hovered, focused: bool,
	min_height, width: f32,
) -> Prepared_Navigation {
	scene := Prepared_Navigation{destination, style}
	row := &scene.style.row
	row.height.min = max(row.height.min, min_height)
	if hovered {row.color = style.hover}
	if focused {row.border = style.focus}
	if width <= 0 {return scene}

	arrow := rl.MeasureTextLine(style.arrow.font, style.arrow.size, NAV_ARROW, 0).x
	room := width - f32(row.padding.left + row.padding.right + row.gap) - arrow
	wrap :: proc(label: string, text: nendo.Text_Style, room: f32) -> string {
		if label == "" || room <= 0 {return label}
		if rl.MeasureTextLine(text.font, text.size, label, 0).x <= room {return label}
		lines := wrapped_lines(label, room, text.size, .Plain, plain_font = text.font)
		if len(lines) <= 1 {return label}
		parts := make([]string, len(lines), context.temp_allocator)
		for line, i in lines {parts[i] = label[line.start:line.end]}
		return strings.join(parts, "\n", context.temp_allocator)
	}
	scene.destination.title = wrap(destination.title, style.title, room)
	scene.destination.detail = wrap(destination.detail, style.detail, room)
	return scene
}

@(private)
present_navigation :: proc(scene: Prepared_Navigation) {
	d, style := scene.destination, scene.style
	if nendo.box(nendo.id(d.id))(style.row) {
		if style.leading {nendo.text(NAV_ARROW, style.arrow)}
		if nendo.box(nendo.id_local("RowLabels"))(style.labels) {
			nendo.text(d.title, style.title)
			if d.detail != "" {nendo.text(d.detail, style.detail)}
		}
		if !style.leading {nendo.text(NAV_ARROW, style.arrow)}
	}
}
