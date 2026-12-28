package main

import "core:math"
import "core:strconv"
import "core:strings"

GCODE_MAX_SEGS :: 2_000_000

@(private = "file")
gcode_positive :: proc(text: string) -> f32 {
	value, ok := strconv.parse_f32(strings.trim_space(text))
	return ok && value > 0 && value < 100 ? value : 0
}

@(private = "file")
gcode_filament_area :: proc(text: string) -> f32 {
	diameter := f32(1.75)
	key :: "; filament_diameter = "
	if at := strings.index(text, key); at >= 0 {
		value := text[at + len(key):]
		if end := strings.index_any(value, ",;\r\n"); end >= 0 {value = value[:end]}
		if stated := gcode_positive(value); stated > 0 {diameter = stated}
	}
	return math.PI / 4 * diameter * diameter
}

// Extrusion segments from the move stream: G0/G1 with a positive E
// delta and actual motion. Handles absolute/relative modes (G90/G91,
// M82/M83) and E resets (G92). G-code is Z-up; the renderer is Y-up,
// so axes map (x, y, z) → (x, z, y).
parse_gcode :: proc(data: []u8) -> ([]f32, bool) {
	x, y, z, e: f32
	abs_move, abs_e := true, true
	segs := make([dynamic]f32)
	widths := make([dynamic]f32)
	defer delete(widths)
	text := string(data)
	stated_width, stated_height, height, layer_z: f32
	inches := false
	filament := gcode_filament_area(text)
	area := filament

	for line in strings.split_lines_iterator(&text) {
		l := strings.trim_space(line)
		if semi := strings.index_byte(l, ';'); semi >= 0 {
			comment := l[semi + 1:]
			if colon := strings.index_byte(comment, ':'); colon >= 0 {
				switch strings.trim_space(comment[:colon]) {
				case "WIDTH", "LINE_WIDTH":
					stated_width = gcode_positive(comment[colon + 1:])
				case "HEIGHT", "LAYER_HEIGHT":
					stated_height = gcode_positive(comment[colon + 1:])
				}
			}
			l = strings.trim_space(l[:semi])
		}
		if len(l) == 0 {
			continue
		}

		fields := l
		cmd, _ := strings.fields_iterator(&fields)
		switch cmd {
		case "G90":
			abs_move, abs_e = true, true
		case "G91":
			abs_move, abs_e = false, false
		case "M82":
			abs_e = true
		case "M83":
			abs_e = false
		case "G20":
			inches = true
		case "G21":
			inches = false
		case "M200":
			for tok in strings.fields_iterator(&fields) {
				if tok[0] == 'D' {area = gcode_positive(tok[1:]) > 0 ? 1 : filament}
			}

		case "G92":
			for tok in strings.fields_iterator(&fields) {
				if v, ok := strconv.parse_f32(tok[1:]); ok {
					switch tok[0] {
					case 'X':
						x = v
					case 'Y':
						y = v
					case 'Z':
						z = v
					case 'E':
						e = v
					}
				}
			}

		case "G0", "G1":
			nx, ny, nz, ne := x, y, z, e
			for tok in strings.fields_iterator(&fields) {
				if len(tok) < 2 {
					continue
				}
				v, ok := strconv.parse_f32(tok[1:])
				if !ok {
					continue
				}
				switch tok[0] {
				case 'X':
					nx = abs_move ? v : x + v
				case 'Y':
					ny = abs_move ? v : y + v
				case 'Z':
					nz = abs_move ? v : z + v
				case 'E':
					ne = abs_e ? v : e + v
				}
			}
			extruding := ne > e && (nx != x || ny != y || nz != z)
			if extruding && len(segs) / 6 < GCODE_MAX_SEGS {
				append(&segs, x, z, y, nx, nz, ny)
				width := stated_width
				if width == 0 && nz == z {
					if nz != layer_z {
						height = nz > layer_z ? nz - layer_z : nz
						layer_z = nz
					}
					bead := stated_height > 0 ? stated_height : height
					width = (ne - e) * area / (bead * math.hypot(nx - x, ny - y))
					if !(width > 0.05 && width < 5) {width = 0}
				}
				append(&widths, inches ? 0 : width)
			}
			x, y, z, e = nx, ny, nz, ne
		}
	}

	if len(segs) == 0 {
		delete(segs)
		return nil, false
	}
	radius := f32(glb_normalize(segs[:]))
	for &width in widths {width = min(width / radius, 1)}
	append(&segs, ..widths[:])
	return segs[:], true
}
