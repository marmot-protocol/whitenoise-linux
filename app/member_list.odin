package main

import "core:strings"

import marmot "../marmot"

@(private)
Member_List_Row :: struct {
	npub, name, display_name: string,
	admin:                    bool,
}

@(private)
member_list_csv :: proc(rows: []Member_List_Row, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	strings.write_string(&b, "npub,name,display_name,admin\n")
	for row in rows {
		member_list_field(&b, row.npub)
		strings.write_byte(&b, ',')
		member_list_field(&b, member_list_name(row.name))
		strings.write_byte(&b, ',')
		member_list_field(&b, member_list_name(row.display_name))
		strings.write_string(&b, row.admin ? ",true\n" : ",false\n")
	}
	return strings.to_string(b)
}

@(private = "file")
member_list_field :: proc(b: ^strings.Builder, value: string) {
	if strings.contains_any(value, ",\"") {
		csv_field(b, value)
	} else {
		strings.write_string(b, value)
	}
}

// Keep names on one line and prevent leading spreadsheet formula markers.
@(private = "file")
member_list_name :: proc(value: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	space := false
	for r in value {
		switch {
		case r < 0x20 || (r >= 0x7f && r <= 0x9f) || member_list_space(r):
			space = true
		case r == 0x61c ||
		     (r >= 0x200e && r <= 0x200f) ||
		     (r >= 0x202a && r <= 0x202e) ||
		     (r >= 0x2066 && r <= 0x2069):
		case:
			if strings.builder_len(b) == 0 {
				if strings.contains_rune("=+-@", r) {strings.write_byte(&b, '\'')}
			} else if space {
				strings.write_byte(&b, ' ')
			}
			space = false
			strings.write_rune(&b, r)
		}
	}
	return strings.to_string(b)
}

// Match Android's Kotlin separators. Unlike unicode.is_space, these leave
// zero-width spaces and BOMs intact, and let the sanitizer drop bidi marks.
@(private = "file")
member_list_space :: proc(r: rune) -> bool {
	switch r {
	case ' ', 0xa0, 0x1680, 0x2000 ..= 0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000:
		return true
	}
	return false
}
