package main

import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

import rl "sdlrl"

// Emoji art sets the user picks in Appearance. Each is staged by
// scripts/build.sh as res_dir()/emoji/<dir>/ tiles plus the catalog's
// pixel pack at res_dir()/emoji/<dir>.bin. Noto is first so older
// settings files, which lack the field, get it.
Emoji_Set :: enum {
	Noto,
	Twemoji,
	OpenMoji,
}
@(private)
EMOJI_SET_DIRS := [Emoji_Set]string {
	.Noto     = "noto",
	.Twemoji  = "twemoji",
	.OpenMoji = "openmoji",
}
@(private)
EMOJI_SET_NAMES := [Emoji_Set]string {
	.Noto     = "Noto",
	.Twemoji  = "Twemoji",
	.OpenMoji = "OpenMoji",
}
@(private)
emoji_set: Emoji_Set
// Read-only mapped tiles avoid copying the whole pack into the heap.
@(private)
emoji_pack: []u8

// Pack tiles upload on demand. A pack miss waits for the preview worker
// to look for PNG art. A cached nil means no art was found.
emoji_tex_cache: map[string]^rl.Texture2D

@(private = "file")
picker_uploads: [16]string
@(private = "file")
picker_upload_count: int

@(private)
EMOJI_SIDE :: 128 // matches scripts/emoji-source.sh and scripts/emoji-pack.c
@(private)
EMOJI_RECORD_BYTES :: 1 + EMOJI_SIDE * EMOJI_SIDE * 4
@(private)
emoji_pixels: map[string][]u8

// Plain UI text shares the tile cache with messages. Resolve whole
// graphemes so flags, skin tones, and joined emoji occupy one cell.
// Private-use graphemes count too (OpenMoji's E000 goldfish), and so
// does any grapheme carrying VS16 or a ZWJ: "\u2B21\uFE0F\u200D\U0001F7E8"
// starts with a text symbol but asks for emoji presentation. Graphemes
// no set draws fall back to the text glyph.
@(private)
text_emoji :: proc(text: string) -> ^rl.Texture2D {
	if len(text) == 0 || (len(text) == 1 && text[0] < 0x80) {return nil}
	if strings.contains(text, "\uFE0E") {return nil}
	r, _ := utf8.decode_rune_in_string(text)
	if !unicode.is_emoji_extended_pictographic(r) &&
	   !unicode.is_regional_indicator(r) &&
	   !(r >= 0xE000 && r <= 0xF8FF) &&
	   !strings.contains(text, "\uFE0F") &&
	   !strings.contains(text, "\u200D") &&
	   !strings.contains(text, "\u20E3") {
		return nil
	}
	return emoji_tex(text)
}

// Picker catalog: the base rows from emoji-catalog.tsv, shared by every
// set, then the active set's own emoji/<set>-extras.tsv rows when it
// has any. Each row is an emoji plus a lowercase search name; the
// set's pack holds one pixel record per row in that order.
Emoji_Entry :: struct {
	emoji:  string,
	name:   string,
	pixels: []u8,
}
emoji_catalog: [dynamic]Emoji_Entry
@(private)
Emoji_Group :: enum {
	Custom,
	Marmot,
	Smileys,
	People,
	Nature,
	Food,
	Travel,
	Activities,
	Objects,
	Symbols,
	Flags,
}
@(private)
emoji_group_rows: [Emoji_Group][dynamic]int

// The bundle preserves the pinned Unicode catalog order. These are the
// first entries of each group; set-specific extras follow the base catalog.
@(private = "file")
EMOJI_GROUP_START := [Emoji_Group]string {
	.Custom     = "",
	.Marmot     = "",
	.Smileys    = "",
	.People     = "👋",
	.Nature     = "🐵",
	.Food       = "🍇",
	.Travel     = "🌍",
	.Activities = "🎃",
	.Objects    = "👓",
	.Symbols    = "🏧",
	.Flags      = "🏁",
}
@(private)
emoji_base_rows: int
@(private)
emoji_extras: []u8 // backs the extras rows' emoji strings

load_emoji_catalog :: proc() {
	catalog, _ := filepath.join({res_dir(), "emoji-catalog.tsv"}, context.temp_allocator)
	data, err := os.read_entire_file(catalog, context.allocator)
	if err != nil {
		fmt.eprintfln("emoji: catalog missing: %v", err)
		return
	}
	if cap(emoji_catalog) < 2048 {reserve(&emoji_catalog, 2048)}
	catalog_append(data)
	emoji_base_rows = len(emoji_catalog)
}

// "emoji<TAB>search words" lines; the emoji strings slice into `data`.
@(private = "file")
catalog_append :: proc(data: []u8) {
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		tab := strings.index_byte(line, '\t')
		if tab <= 0 {
			continue
		}
		append(
			&emoji_catalog,
			Emoji_Entry{emoji = line[:tab], name = strings.to_lower(line[tab + 1:])},
		)
	}
}

// Make `set` the art every emoji draws with: drop the old pack, extras
// rows and every texture made from them, then load the set's extras
// and point the catalog at its pack. A missing pack leaves rows without
// pixels (the picker hides them); tiles still load from the set folder.
emoji_set_load :: proc(set: Emoji_Set) {
	emoji_reflow()
	emoji_set = set
	picker_upload_count = 0
	for &rows in emoji_group_rows {clear(&rows)}
	for key, tex in emoji_tex_cache {
		if tex != nil {
			rl.UnloadTexture(tex^)
			free(tex)
		}
		delete(key)
	}
	clear(&emoji_tex_cache)
	clear(&emoji_pixels)
	for &entry in emoji_catalog {
		entry.pixels = nil
	}
	for entry in emoji_catalog[emoji_base_rows:] {
		delete(entry.name)
	}
	resize(&emoji_catalog, emoji_base_rows)
	delete(emoji_extras)
	emoji_extras = nil
	emoji_pack_unmap()

	extras := fmt.tprintf("%s/emoji/%s-extras.tsv", res_dir(), EMOJI_SET_DIRS[set])
	if os.exists(extras) {
		data, err := os.read_entire_file(extras, context.allocator)
		if err != nil {
			fmt.eprintfln("emoji: couldn't read %s: %v", extras, err)
		} else {
			emoji_extras = data
			if cap(emoji_catalog) < 2048 {reserve(&emoji_catalog, 2048)}
	catalog_append(data)
		}
	}

	path := fmt.tprintf("%s/emoji/%s.bin", res_dir(), EMOJI_SET_DIRS[set])
	flags := emoji_pack_flags(path, len(emoji_catalog))
	pack, err := virtual.map_file_from_path(path, {.Read})
	if err != nil || len(flags) != len(emoji_catalog) || !emoji_pack_valid(pack, flags) {
		fmt.eprintfln("emoji: missing or invalid pixel pack: %s (%v)", path, err)
		if pack != nil {virtual.unmap_file(pack)}
		return
	}
	emoji_pack = pack
	if cap(emoji_pixels) < len(emoji_catalog) {reserve(&emoji_pixels, len(emoji_catalog))}
	group := Emoji_Group.Smileys
	for &entry, i in emoji_catalog {
		if i >= emoji_base_rows {
			group = .Custom
		} else if group != .Flags &&
		   entry.emoji == EMOJI_GROUP_START[Emoji_Group(int(group) + 1)] {
			group = Emoji_Group(int(group) + 1)
		}
		if flags[i] == 0 {continue}
		offset := 8 + i * EMOJI_RECORD_BYTES
		entry.pixels = pack[offset + 1:offset + EMOJI_RECORD_BYTES]
		emoji_pixels[entry.emoji] = entry.pixels
		append(&emoji_group_rows[group], i)
	}
}

// Each record's presence byte, read through the file. Reading one byte
// per 64 KiB record through the mapping instead faults in the whole
// pack (122 MB for Noto) through readahead and fault-around, though a
// session draws a few dozen tiles. nil when the file can't be read.
@(private = "file")
emoji_pack_flags :: proc(path: string, count: int) -> []u8 {
	file, err := os.open(path)
	if err != nil {return nil}
	defer os.close(file)
	flags := make([]u8, count, context.temp_allocator)
	for i in 0 ..< count {
		offset := i64(8 + i * EMOJI_RECORD_BYTES)
		if n, read_err := os.read_at(file, flags[i:i + 1], offset); n != 1 || read_err != nil {
			return nil
		}
	}
	return flags
}

@(private)
emoji_pack_unmap :: proc() {
	if emoji_pack != nil {virtual.unmap_file(emoji_pack)}
	emoji_pack = nil
}

// Fixed-size RGBA records need no runtime image parser or helper process.
// flags holds one presence byte per catalog entry.
@(private)
emoji_pack_valid :: proc(data: []u8, flags: []u8) -> bool {
	if len(data) < 8 || string(data[:4]) != "WNE1" {return false}
	stored := u32(data[4]) | u32(data[5]) << 8 | u32(data[6]) << 16 | u32(data[7]) << 24
	count := len(flags)
	if u64(stored) != u64(count) || len(data) != 8 + count * EMOJI_RECORD_BYTES {return false}
	for flag in flags {
		if flag > 1 {return false}
	}
	return true
}

emoji_tex :: proc(emoji: string) -> ^rl.Texture2D {
	// ":code:" is a custom emoji (recents, reaction chips); its own
	// cache handles it, and removal stays visible without a stale entry.
	if code, custom := emoji_shortcode(emoji); custom {
		return custom_tex_by_code(code)
	}
	if cached, ok := emoji_tex_cache[emoji]; ok {
		return cached
	}

	pixels := emoji_pixels[emoji]
	if len(pixels) == 0 {
		emoji_preview_queue(.Other_Set, emoji)
		return nil
	}
	tex := emoji_upload({data = raw_data(pixels), width = EMOJI_SIDE, height = EMOJI_SIDE})
	emoji_tex_cache[strings.clone(emoji)] = tex
	return tex
}

@(private)
emoji_upload :: proc(img: rl.Image) -> ^rl.Texture2D {
	texture := rl.LoadTextureFromImage(img)
	if texture.tex == nil {return nil}
	tex := new(rl.Texture2D)
	tex^ = texture
	return tex
}

@(private)
picker_emoji_tex :: proc(emoji: string) -> Picker_Art {
	if code, custom := emoji_shortcode(emoji); custom {return picker_shortcode_tex(code)}
	if tex, loaded := emoji_tex_cache[emoji]; loaded {return {tex = tex}}
	if len(emoji_pixels[emoji]) == 0 {
		emoji_preview_queue(.Other_Set, emoji)
	} else if picker_upload_count < len(picker_uploads) {
		for queued in picker_uploads[:picker_upload_count] {
			if queued == emoji {return {pending = true}}
		}
		picker_uploads[picker_upload_count] = emoji
		picker_upload_count += 1
	}
	return {pending = true}
}

// Upload these fixed-size tiles after present. Decoding other images stays on the worker.
@(private)
picker_upload_tick :: proc() {
	for emoji in picker_uploads[:picker_upload_count] {emoji_tex(emoji)}
	picker_upload_count = 0
}

// The active set's tile, else the first other set that draws the emoji,
// so an emoji only OpenMoji has (its E000 goldfish) still renders as
// OpenMoji art under Noto or Twemoji.
@(private)
emoji_image :: proc(emoji: string, set := emoji_set) -> rl.Image {
	name := strings.builder_make(context.temp_allocator)
	for r in emoji {
		if r == 0xFE0F {
			continue
		}
		if strings.builder_len(name) > 0 {
			strings.write_byte(&name, '-')
		}
		fmt.sbprintf(&name, "%x", i32(r))
	}

	if image := emoji_set_image(set, strings.to_string(name)); image.data != nil {
		return image
	}
	for fallback in Emoji_Set {
		if fallback == set {
			continue
		}
		if image := emoji_set_image(fallback, strings.to_string(name)); image.data != nil {
			return image
		}
	}
	return {}
}

@(private = "file")
emoji_set_image :: proc(set: Emoji_Set, name: string) -> rl.Image {
	path := fmt.tprintf("%s/emoji/%s/%s.png", res_dir(), EMOJI_SET_DIRS[set], name)
	if !os.exists(path) {
		return {}
	}
	return rl.LoadImage(strings.clone_to_cstring(path, context.temp_allocator))
}

PAGE_ICONS := [Page]string {
	.Chats    = ICON_CHATS,
	.Contacts = ICON_PEOPLE,
	.Archived = ICON_ARCHIVE,
	.Settings = ICON_SETTINGS,
	.Profile  = ICON_PROFILE,
}
