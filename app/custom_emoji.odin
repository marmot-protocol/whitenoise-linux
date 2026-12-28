package main

// Custom :shortcode: emoji live under <config>/emoji/, with imported
// sets in manifest-tracked subdirectories. The basename stem is the
// shortcode. A message using one ships the
// image alongside it with a NIP-30 emoji tag, so it renders for the
// group too; see emoji_tags in workers.odin.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:thread"

import "nendo"
import rl "sdlrl"

import marmot "../marmot"

custom_emoji_names: [dynamic]string // filenames under emoji_dir()
@(private)
custom_emoji_slots: map[string]int
custom_emoji_scanned: bool
custom_emoji_textures: map[string]^rl.Texture2D

@(private)
picker_pack_icons: map[string]^rl.Texture2D

@(private)
Picker_Art :: struct {
	tex:     ^rl.Texture2D,
	pending: bool,
}

@(private)
Emoji_Save_Job :: struct {
	worker:                  ^thread.Thread,
	phase:                   enum {
		Stage,
		Publish,
		Cleanup,
		Done,
	},
	source, directory, name: string,
	staging, error:          string,
	previous_name:           string,
	previous_bytes:          []u8,
	worker_allocator:        mem.Allocator,
	retired:                 [dynamic]string,
	rescan:                  bool,
	canceled:                bool, // owned by the UI thread
}

@(private)
EMOJI_SAVE_INPUT_MAX :: 128 * 1024 * 1024 // decoder_ipc.h's WN_IMAGE_INPUT_MAX

@(private)
Emoji_Preview_Kind :: enum {
	File,
	Pack_Icon,
	Builtin,
	Other_Set,
}

@(private = "file")
emoji_preview: struct {
	worker:          ^thread.Thread,
	directory:       string,
	revision:        u64,
	set:             Emoji_Set,
	count:           int,
	items:           [8]struct {
		kind:    Emoji_Preview_Kind,
		key:     string,
		builtin: int,
		image:   rl.Image,
	},
	retry_fallbacks: bool,
}
@(private = "file")
emoji_revision: u64

@(private)
MARMOT_EMOJI :: "marmot"

// Built-in shortcodes shipped in the binary, always available and not
// removable. A user file with the same code takes precedence.
BUILTIN_EMOJI := [13]struct {
	code: string,
	png:  []u8,
} {
	{MARMOT_EMOJI, #load("assets/marmot.png")},
	// The logomark on its dark tile, so it reads on light themes too.
	{"wn", #load("assets/wn.png")},
	{"marmot_classic", #load("assets/marmot_classic.png")},
	{"marmot_wave", #load("assets/marmot_wave.png")},
	{"marmot_yes", #load("assets/marmot_yes.png")},
	{"marmot_laugh", #load("assets/marmot_laugh.png")},
	{"marmot_love", #load("assets/marmot_love.png")},
	{"marmot_party", #load("assets/marmot_party.png")},
	{"marmot_fire", #load("assets/marmot_fire.png")},
	{"marmot_wow", #load("assets/marmot_wow.png")},
	{"marmot_smirk", #load("assets/marmot_smirk.png")},
	{"marmot_cry", #load("assets/marmot_cry.png")},
	{"marmot_angry", #load("assets/marmot_angry.png")},
}
builtin_emoji_tex: [len(BUILTIN_EMOJI)]^rl.Texture2D
@(private = "file")
builtin_emoji_failed: [len(BUILTIN_EMOJI)]bool

emoji_dir :: proc(allocator := context.temp_allocator) -> string {
	path := settings_path(allocator)
	return fmt.aprintf("%s/emoji", path[:len(path) - len("/settings.json")], allocator = allocator)
}

// Shortcode of a stored file: the filename stem ("party.png" → "party").
emoji_code :: proc(name: string) -> string {
	name := emoji_basename(name)
	if dot := strings.last_index_byte(name, '.'); dot > 0 {
		return name[:dot]
	}
	return name
}

@(private)
emoji_basename :: proc(name: string) -> string {
	if slash := strings.last_index_byte(name, '/'); slash >= 0 {return name[slash + 1:]}
	return name
}

// First click arms this file. The second removes it. The arm is the
// filename, so a rescan that reorders the chips cannot confirm another.
emoji_remove :: proc(ui: ^Ui_State, name: string) {
	if emoji_sets_writing(ui) || ui.emoji_save != nil {return}
	if !owned_arm(ui, fmt.tprintf("EmojiDelete:%s", name)) {
		return
	}
	os.remove(fmt.tprintf("%s/%s", emoji_dir(), name))
	emoji_forget_file(name)
	custom_emoji_scan()
}

@(private = "file")
emoji_forget_file :: proc(name: string) {
	for textures in ([2]^map[string]^rl.Texture2D{&custom_emoji_textures, &picker_pack_icons}) {
		old, ok := textures^[name]
		if !ok {continue}
		if old != nil {
			rl.UnloadTexture(old^)
			free(old)
		}
		key, _ := delete_key(textures, name)
		delete(key)
	}
	// A running decode has a revision. Queued work has not taken one yet.
	if emoji_preview.worker == nil {
		for i := emoji_preview.count - 1; i >= 0; i -= 1 {
			item := emoji_preview.items[i]
			if item.key != name || (item.kind != .File && item.kind != .Pack_Icon) {continue}
			delete(item.key)
			emoji_preview.count -= 1
			copy(emoji_preview.items[i:], emoji_preview.items[i + 1:emoji_preview.count + 1])
		}
	}
}

custom_emoji_scan :: proc() {
	// Neither writer's intermediate filenames belong in the catalog.
	if g_ui != nil && (emoji_sets_writing(g_ui) || emoji_save_publishing(g_ui)) {return}
	coordinate: string
	if g_ui != nil {
		if pack := picker_pack_at(g_ui.picker_pack, g_ui.picker_pack_revision); pack != nil {
			coordinate = strings.clone(pack.coordinate, context.temp_allocator)
		}
	}
	emoji_reflow()
	emoji_revision += 1
	custom_emoji_scanned = true
	clear(&custom_emoji_slots)
	for name in custom_emoji_names {
		delete(name)
	}
	clear(&custom_emoji_names)
	emoji_sources_clear()
	emoji_scan_files(emoji_dir(), &custom_emoji_names, &emoji_sources, &picker_emoji_packs)
	custom_emoji_index()
	if g_ui == nil || coordinate == "" {return}
	g_ui.picker_pack, g_ui.picker_pack_revision = 0, 0
	for pack, i in picker_emoji_packs {
		if pack.coordinate != coordinate {continue}
		g_ui.picker_pack, g_ui.picker_pack_revision = i + 1, emoji_revision
		break
	}
}

@(private = "file")
emoji_preview_worker :: proc(_: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	for &item in emoji_preview.items[:emoji_preview.count] {
		switch item.kind {
		case .File, .Pack_Icon:
			item.image = rl.LoadImage(fmt.ctprintf("%s/%s", emoji_preview.directory, item.key))
			if item.kind == .Pack_Icon {item.image = image_fit(item.image, 96)}
		case .Builtin:
			png := BUILTIN_EMOJI[item.builtin].png
			item.image = rl.LoadImageFromMemory(".png", raw_data(png), i32(len(png)))
		case .Other_Set:
			item.image = emoji_image(item.key, emoji_preview.set)
		}
		free_all(context.temp_allocator)
	}
}

@(private)
Emoji_Preview_End :: enum {
	Publish,
	Discard,
}

// A tile arriving or disappearing can change line breaks and row heights.
@(private)
emoji_reflow :: proc() {
	wrap_flush = true
	if g_ui == nil {return}
	for &msg in g_ui.messages {
		msg.row_measure = {}
	}
}

// A texture handed out before its pixels were decoded (custom_emoji_texture,
// builtin_tex_by_code): layouts treat its shortcode as known and draw
// nothing until emoji_preview_finish uploads into it in place.
@(private)
emoji_unfilled :: proc(tex: ^rl.Texture2D) -> bool {
	return tex != nil && tex.tex == nil
}

// Upload into a handed-out texture. False when the image is unusable;
// the caller frees it then, after this frame has drawn.
@(private = "file")
emoji_fill :: proc(tex: ^rl.Texture2D, image: rl.Image) -> bool {
	texture := rl.LoadTextureFromImage(image)
	if texture.tex == nil {return false}
	tex^ = texture
	return true
}

@(private)
emoji_preview_finish :: proc(end: Emoji_Preview_End) {
	publish := end == .Publish && emoji_preview.worker != nil
	if emoji_preview.worker != nil {
		thread.join(emoji_preview.worker)
		thread.destroy(emoji_preview.worker)
	}
	reflow := publish && emoji_preview.retry_fallbacks
	for item in emoji_preview.items[:emoji_preview.count] {
		keep_key := false
		if publish {
			switch item.kind {
			case .File:
				if emoji_preview.revision != emoji_revision {break}
				tex, cached := custom_emoji_textures[item.key]
				if !cached {
					custom_emoji_textures[item.key] = emoji_upload(item.image)
					keep_key = true
				} else if emoji_unfilled(tex) {
					if !emoji_fill(tex, item.image) {
						free(tex)
						custom_emoji_textures[item.key] = nil
						reflow = true
					} else if tex.width != tex.height {
						reflow = true
					}
				}
			case .Pack_Icon:
				if _, cached := picker_pack_icons[item.key];
				   !cached && emoji_preview.revision == emoji_revision {
					picker_pack_icons[item.key] = emoji_upload(item.image)
					keep_key = true
				}
			case .Builtin:
				tex := builtin_emoji_tex[item.builtin]
				if tex == nil {
					tex = emoji_upload(item.image)
					builtin_emoji_tex[item.builtin] = tex
					builtin_emoji_failed[item.builtin] = tex == nil
				} else if emoji_unfilled(tex) && !emoji_fill(tex, item.image) {
					free(tex)
					builtin_emoji_tex[item.builtin] = nil
					builtin_emoji_failed[item.builtin] = true
					reflow = true
				}
			case .Other_Set:
				if _, cached := emoji_tex_cache[item.key];
				   !cached && emoji_preview.set == emoji_set {
					tex := emoji_upload(item.image)
					emoji_tex_cache[item.key] = tex
					reflow = reflow || tex != nil
					keep_key = true
				}
			}
		}
		if !keep_key {delete(item.key)}
		rl.UnloadImage(item.image)
	}
	if reflow {emoji_reflow()}
	if publish {frame_wake()}
	delete(emoji_preview.directory)
	emoji_preview = {}
}

// A full batch gives a fallback lookup's slot to a File, Pack_Icon or
// Builtin image, which is on screen now. Publish lays text out again, and
// that layout queues the dropped lookup again.
@(private)
emoji_preview_room :: proc() -> bool {
	if emoji_preview.count < len(emoji_preview.items) {return true}
	for item in emoji_preview.items {
		if item.kind == .Other_Set {return true}
	}
	return false
}

@(private)
emoji_preview_queue :: proc(kind: Emoji_Preview_Kind, key: string, builtin := 0) {
	if emoji_preview.worker != nil {
		// Text measured while the batch is busy must look up missing tiles again.
		if kind == .Other_Set {emoji_preview.retry_fallbacks = true}
		return
	}
	for item in emoji_preview.items[:emoji_preview.count] {
		if item.key == key &&
		   item.builtin == builtin &&
		   (item.kind == kind || (kind == .Pack_Icon && item.kind == .File)) {return}
	}
	slot := emoji_preview.count
	if slot < len(emoji_preview.items) {
		emoji_preview.count += 1
	} else {
		if kind == .Other_Set {
			emoji_preview.retry_fallbacks = true
			return
		}
		slot = -1
		for item, i in emoji_preview.items {
			if item.kind == .Other_Set {
				slot = i
				break
			}
		}
		if slot < 0 {return}
		delete(emoji_preview.items[slot].key)
		emoji_preview.retry_fallbacks = true
	}
	emoji_preview.items[slot] = {
		kind    = kind,
		key     = strings.clone(key),
		builtin = builtin,
	}
}

@(private)
settings_emoji_tick :: proc(ui: ^Ui_State) {
	picker_upload_tick()
	if emoji_preview.worker != nil && thread.is_done(emoji_preview.worker) {
		emoji_preview_finish(.Publish)
	}
	if job := ui.emoji_save; job != nil {
		pause_previews := emoji_save_advance(ui, .Publish)
		if job.phase == .Done {
			emoji_save_finish(ui)
		} else if pause_previews {
			return
		}
	}
	if emoji_preview.worker != nil {return}
	if ui.picker_open {picker_pack_queue()}
	if settings_workspace_visible(ui) && ui.settings_section == .Chats && !settings_index(ui) {
		settings_emoji_queue(ui)
	}
	if emoji_preview.count == 0 {return}
	emoji_preview.revision = emoji_revision
	emoji_preview.set = emoji_set
	emoji_preview.directory = strings.clone(emoji_dir())
	emoji_preview.worker = thread.create(emoji_preview_worker)
	thread.start(emoji_preview.worker)
}

@(private = "file")
picker_pack_queue :: proc() {
	rail := nendo.element(nendo.id("PickerCategories"))
	if !rail.found {return}
	for pack, i in picker_emoji_packs {
		if !emoji_preview_room() {break}
		if !picker_pack_art(pack.sample).pending {continue}
		chip := nendo.element(nendo.id("PickerCategory", u32(len(PICKER_CATEGORIES) + i)))
		b, r := chip.rect, rail.rect
		if chip.found &&
		   b.x < r.x + r.width &&
		   b.x + b.width > r.x &&
		   b.y < r.y + r.height &&
		   b.y + b.height > r.y {emoji_preview_queue(.Pack_Icon, pack.sample)}
	}
}

@(private)
picker_pack_art :: proc(sample: string) -> Picker_Art {
	if tex := custom_emoji_textures[sample];
	   tex != nil && !emoji_unfilled(tex) {return {tex = tex}}
	tex, cached := picker_pack_icons[sample]
	return {tex, !cached}
}

@(private = "file")
settings_emoji_queue :: proc(ui: ^Ui_State) {
	page := nendo.element(nendo.id("SettingsPage")).rect
	queue :: proc(name: string) {
		if name == "" {return}
		if tex, cached := custom_emoji_textures[name]; cached && !emoji_unfilled(tex) {return}
		emoji_preview_queue(.File, name)
	}
	for emoji, i in ui.prefs.quick_reactions {
		code, custom := emoji_shortcode(emoji)
		if !custom {continue}
		chip := nendo.element(nendo.id("QuickChip", u32(i)))
		if chip.found &&
		   chip.rect.y < page.y + page.height &&
		   chip.rect.y + chip.rect.height > page.y {
			queue(emoji_file_for(code))
		}
	}
	for name, i in custom_emoji_names {
		if !emoji_preview_room() {break}
		row := nendo.element(nendo.id("EmojiChip", u32(i)))
		if !row.found || row.rect.y >= page.y + page.height {break}
		if row.rect.y + row.rect.height > page.y {queue(name)}
	}
}

@(private)
picker_shortcode_tex :: proc(code: string) -> Picker_Art {
	if name := emoji_file_for(code); name != "" {return picker_file_tex(name)}
	for b, i in BUILTIN_EMOJI {
		if b.code == code {return picker_builtin_tex(i)}
	}
	return {tex = remote_emoji_tex[code]}
}

@(private = "file")
picker_file_tex :: proc(name: string) -> Picker_Art {
	if tex, loaded := custom_emoji_textures[name];
	   loaded && !emoji_unfilled(tex) {return {tex = tex}}
	emoji_preview_queue(.File, name)
	return {pending = true}
}

@(private = "file")
picker_builtin_tex :: proc(i: int) -> Picker_Art {
	tex := builtin_emoji_tex[i]
	if (tex != nil && !emoji_unfilled(tex)) || builtin_emoji_failed[i] {return {tex = tex}}
	emoji_preview_queue(.Builtin, "", i)
	return {pending = true}
}

@(private)
picker_custom_tex :: proc(slot: u32) -> Picker_Art {
	if int(slot) < len(custom_emoji_names) {return picker_file_tex(custom_emoji_names[slot])}
	return picker_builtin_tex(int(slot) - len(custom_emoji_names))
}

// The texture for a stored file, nil for a bad one. The file is read
// and decoded on the preview worker: the first call hands out an empty
// texture that fills in place a frame or two later (emoji_unfilled),
// and every call until then asks for it again.
custom_emoji_texture :: proc(name: string) -> ^rl.Texture2D {
	tex, ok := custom_emoji_textures[name]
	if !ok {
		tex = new(rl.Texture2D)
		custom_emoji_textures[strings.clone(name)] = tex
	}
	if emoji_unfilled(tex) {emoji_preview_queue(.File, name)}
	return tex
}

// Texture for a shortcode, nil when undefined.
custom_tex_by_code :: proc(code: string) -> ^rl.Texture2D {
	if name := emoji_file_for(code); name != "" {
		return custom_emoji_texture(name)
	}
	if tex := builtin_tex_by_code(code); tex != nil {
		return tex
	}
	return remote_emoji_tex[code]
}

// Built-in artwork stays independent of user shortcode overrides.
@(private)
builtin_tex_by_code :: proc(code: string) -> ^rl.Texture2D {
	for b, i in BUILTIN_EMOJI {
		if b.code != code {
			continue
		}
		if builtin_emoji_failed[i] {
			return nil
		}
		if builtin_emoji_tex[i] == nil {
			builtin_emoji_tex[i] = new(rl.Texture2D)
		}
		if emoji_unfilled(builtin_emoji_tex[i]) {
			emoji_preview_queue(.Builtin, "", i)
		}
		return builtin_emoji_tex[i]
	}
	return nil
}

// Parse a :shortcode: starting at text[i] (text[i] == ':'). Returns
// the index past the closing ':' and the texture; nil = not a known
// shortcode, render literally.
shortcode_at :: proc(text: string, i: int) -> (end: int, tex: ^rl.Texture2D) {
	j := i + 1
	for j < len(text) && j - i <= 64 {
		c := text[j]
		if c == ':' {
			break
		}
		alnum := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')
		if !alnum && c != '_' && c != '-' {
			return 0, nil
		}
		j += 1
	}
	if j >= len(text) || text[j] != ':' || j == i + 1 {
		return 0, nil
	}
	return j + 1, custom_tex_by_code(text[i + 1:j])
}

@(private)
Emoji_Match_Mode :: enum {
	Cache_Only,
	Check_Files,
}

@(private)
Picker_Custom :: struct {
	code: string,
	slot: u32,
}

@(private)
picker_pack_at :: proc(index: int, revision: u64) -> ^Picker_Emoji_Pack {
	if revision != emoji_revision || index <= 0 || index > len(picker_emoji_packs) {return nil}
	return &picker_emoji_packs[index - 1]
}

@(private)
picker_custom_matches :: proc(ui: ^Ui_State) -> ([]Picker_Custom, u64) {
	if query := picker_query(ui); query != "" {return picker_custom(query)}
	if pack := picker_pack_at(ui.picker_pack, ui.picker_pack_revision); pack != nil {
		matches := make([dynamic]Picker_Custom, 0, len(pack.slots), context.temp_allocator)
		for slot in pack.slots {
			name := custom_emoji_names[slot]
			if tex, loaded := custom_emoji_textures[name]; loaded && tex == nil {continue}
			append(&matches, Picker_Custom{emoji_code(name), slot})
		}
		return matches[:], emoji_revision
	}
	if ui.picker_group == .Custom {return picker_custom("")}
	if ui.picker_group == .Marmot {
		matches := make([dynamic]Picker_Custom, 0, len(BUILTIN_EMOJI), context.temp_allocator)
		for b, i in BUILTIN_EMOJI {
			if b.code != MARMOT_EMOJI && !strings.has_prefix(b.code, "marmot_") {continue}
			slot := len(custom_emoji_names) + i
			if local, found := emoji_file_slot(b.code); found {
				name := custom_emoji_names[local]
				if tex, loaded := custom_emoji_textures[name]; loaded && tex == nil {continue}
				slot = local
			}
			append(&matches, Picker_Custom{b.code, u32(slot)})
		}
		return matches[:], emoji_revision
	}
	return nil, emoji_revision
}

// Shortcodes containing `query` (the picker search box, or a composer
// ":token"): the user's files, then the builtins (deduped, so a user
// override shows once).
picker_custom :: proc(
	query: string,
	mode := Emoji_Match_Mode.Cache_Only,
) -> (
	[]Picker_Custom,
	u64,
) {
	codes := make([dynamic]Picker_Custom, context.temp_allocator)
	seen := make(map[string]bool, context.temp_allocator)
	filter := strings.to_lower(query, context.temp_allocator)
	for name, i in custom_emoji_names {
		code := emoji_code(name)
		if seen[code] ||
		   filter != "" &&
			   !strings.contains(strings.to_lower(code, context.temp_allocator), filter) {continue}
		// Claim the same file that composing and sending will resolve.
		seen[code] = true
		if tex, loaded := custom_emoji_textures[name]; loaded && tex == nil {continue}
		if mode == .Check_Files && custom_emoji_texture(name) == nil {continue}
		append(&codes, Picker_Custom{code, u32(i)})
	}
	for b, i in BUILTIN_EMOJI {
		if seen[b.code] || filter != "" && !strings.contains(b.code, filter) {continue}
		append(&codes, Picker_Custom{b.code, u32(len(custom_emoji_names) + i)})
	}
	return codes[:], emoji_revision
}

// A picked file waits here until the user names its shortcode.
stage_emoji :: proc(ui: ^Ui_State, path: string) {
	cancel_staged_emoji(ui)
	ui.emoji_staged = strings.clone(path)

	// Prefill the shortcode box with the sanitized filename stem.
	base := filepath.base(path)
	for c in transmute([]u8)emoji_code(base) {
		switch {
		case c >= 'A' && c <= 'Z':
			append(&ui.emoji_name, c + ('a' - 'A'))
		case (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_':
			append(&ui.emoji_name, c)
		case c == '-':
			append(&ui.emoji_name, '_')
		}
	}
	ui.focus = .EmojiName
}

cancel_staged_emoji :: proc(ui: ^Ui_State) {
	if ui.emoji_save != nil {ui.emoji_save.canceled = true}
	delete(ui.emoji_staged)
	ui.emoji_staged = ""
	clear(&ui.emoji_name)
	if ui.focus == .EmojiName {ui.focus = .Compose}
}

// Copy the staged image into the emoji dir as <code>.<ext>. The code
// is sanitized to [a-z0-9_], NIP-30's shortcode alphabet, which is
// also safe as a filename.
save_staged_emoji :: proc(ui: ^Ui_State) {
	if ui.emoji_save != nil || emoji_sets_writing(ui) {return}
	code := strings.builder_make(context.temp_allocator)
	for c in ui.emoji_name {
		switch {
		case c >= 'A' && c <= 'Z':
			strings.write_byte(&code, c + ('a' - 'A'))
		case (c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '_':
			strings.write_byte(&code, c)
		case c == '-':
			strings.write_byte(&code, '_')
		}
	}
	if strings.builder_len(code) == 0 {
		// Each rejected save needs feedback, even after dismissing the same error.
		ui.banner_seen = ""
		set_status(
			ui,
			tr(
				"Couldn't save your emoji. Include at least one ASCII letter, digit, underscore, or hyphen in the name.",
			),
			.Error,
		)
		return
	}
	base := filepath.base(ui.emoji_staged)
	ext := ".png"
	if dot := strings.last_index_byte(base, '.'); dot >= 0 {ext = base[dot:]}
	job := new(Emoji_Save_Job)
	job.source = strings.clone(ui.emoji_staged)
	job.directory = strings.clone(emoji_dir())
	shortcode := strings.to_string(code)
	job.name = fmt.aprintf("%s%s", shortcode, ext)
	if old := emoji_file_for(shortcode); old != "" && strings.index_byte(old, '/') < 0 {
		job.previous_name = strings.clone(old)
	}
	ui.emoji_save = job
	emoji_save_start_worker(job, emoji_save_worker)
}

@(private = "file")
emoji_save_start_worker :: proc(job: ^Emoji_Save_Job, work: proc(_: ^thread.Thread)) {
	job.worker = thread.create(work)
	job.worker.data = job
	thread.start(job.worker)
}

@(private = "file")
emoji_save_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	defer free_all(context.temp_allocator)
	job := (^Emoji_Save_Job)(t.data)
	{
		data, read_error := emoji_save_read(job.source)
		if read_error != "" {job.error = read_error; return}
		defer delete(data)
		image := rl.LoadImageFromMemory("", raw_data(data), i32(len(data)))
		if image.data == nil {
			job.error = N_("Couldn't save your emoji. Choose a valid image and try again.")
			return
		}
		rl.UnloadImage(image)

		job.error = N_("Couldn't save your emoji. Please try again.")
		if err := os.make_directory(job.directory); err != nil && err != .Exist {return}
		staging, staging_err := os.make_directory_temp(job.directory, ".save-*", context.allocator)
		if staging_err != nil {return}
		if os.write_entire_file(fmt.tprintf("%s/.next", staging), data) != nil {
			os.remove_all(staging)
			delete(staging)
			return
		}
		job.staging = staging
	}
	job.worker_allocator = context.allocator
	if job.previous_name != "" {
		job.previous_bytes, _ = emoji_save_read(
			fmt.tprintf("%s/%s", job.directory, job.previous_name),
		)
	}
	job.error = ""
}

@(private = "file")
emoji_save_read :: proc(source: string) -> ([]u8, string) {
	io_error := N_("Couldn't save your emoji. Please try again.")
	flags := os.File_Flags{.Read}
	when ODIN_OS != .Windows {flags += {.Non_Blocking}}
	file, open_err := os.open(source, flags)
	if open_err != nil {return nil, io_error}
	defer os.close(file)
	info, stat_err := os.fstat(file, context.temp_allocator)
	if stat_err != nil {return nil, io_error}
	if info.type != .Regular || info.size <= 0 {
		return nil, N_("Couldn't save your emoji. Choose a valid image and try again.")
	}
	if info.size > EMOJI_SAVE_INPUT_MAX {
		return nil, N_(
			"Couldn't save your emoji. Choose an image no larger than 128 MiB and try again.",
		)
	}
	data := make([]u8, int(info.size))
	if _, err := os.read_full(file, data); err != nil {delete(data); return nil, io_error}
	extra: [1]u8
	if n, err := os.read(file, extra[:]); n != 0 || (err != nil && err != .EOF) {
		delete(data)
		return nil, io_error
	}
	return data, ""
}

// Only publication changes live filenames. Let current readers finish
// first and keep serving previews while staging or waiting on other work.
@(private)
emoji_save_advance :: proc(ui: ^Ui_State, preview_end: Emoji_Preview_End, wait := false) -> bool {
	job := ui.emoji_save
	if job == nil || job.phase == .Done {return false}
	if job.worker != nil {
		if !wait && !thread.is_done(job.worker) {return job.phase == .Publish}
		thread.join(job.worker)
		thread.destroy(job.worker)
		job.worker = nil
		if job.phase != .Stage || job.staging == "" {job.phase = .Done; return false}
	}
	if !job.canceled {
		if backup_reads_emoji(ui) || gemoji_reads_emoji() {return false}
		if emoji_preview.worker != nil {
			if !wait && !thread.is_done(emoji_preview.worker) {return true}
			emoji_preview_finish(preview_end)
		}
	}
	job.phase = job.canceled ? .Cleanup : .Publish
	emoji_save_start_worker(job, emoji_save_publish_worker)
	return job.phase == .Publish
}

@(private = "file")
emoji_save_publish_worker :: proc(t: ^thread.Thread) {
	context.allocator = reload_allocator()
	defer frame_wake()
	defer free_all(context.temp_allocator)
	job := (^Emoji_Save_Job)(t.data)
	if job.phase == .Cleanup {
		os.remove_all(job.staging)
	} else if emoji_replace_file(job) != nil {
		job.error = N_("Couldn't save your emoji. Please try again.")
	}
}

@(private)
emoji_save_publishing :: proc(ui: ^Ui_State) -> bool {
	return ui.emoji_save != nil && ui.emoji_save.phase == .Publish
}

@(private)
emoji_save_finish :: proc(ui: ^Ui_State) {
	job := ui.emoji_save
	ui.emoji_save = nil
	defer {
		for old in job.retired {delete(old, job.worker_allocator)}
		delete(job.retired)
		if job.staging != "" {delete(job.staging, job.worker_allocator)}
		if job.previous_bytes != nil {delete(job.previous_bytes, job.worker_allocator)}
		delete(
			job.previous_name,
		); delete(job.source); delete(job.directory); delete(job.name); free(job)
	}
	if job.rescan {
		for old in job.retired {emoji_forget_file(old)}
		if job.error == "" {emoji_forget_file(job.name)}
		custom_emoji_scan()
	}
	if job.canceled {return}
	if job.error == "" {
		cancel_staged_emoji(ui)
	} else {
		ui.banner_seen = ""
		set_status(ui, tr(job.error), .Error)
	}
}

@(private = "file")
emoji_replace_file :: proc(job: ^Emoji_Save_Job) -> os.Error {
	directory, name, staging := job.directory, job.name, job.staging
	keep_staging := false
	defer {if !keep_staging {os.remove_all(staging)}}
	entries := os.read_directory_by_path(directory, -1, context.temp_allocator) or_return

	code := emoji_code(name)
	target := fmt.tprintf("%s/%s", directory, name)
	current := name
	for entry in entries {
		if entry.name == name {current = name; break}
		if current == name && strings.equal_fold(entry.name, name) {current = entry.name}
	}
	// On a case-insensitive filesystem the destination may already exist.
	if current != name && os.exists(target) {
		if emoji_code(current) != code {return .Invalid_File}
		target = fmt.tprintf("%s/%s", directory, current)
	} else {
		current = name
	}
	// Keep the aliases recoverable until the final rename has succeeded.
	moved := make([dynamic]string, context.temp_allocator)
	published := false
	defer {
		if !published {
			for old in moved {
				if os.rename(
					   fmt.tprintf("%s/%s", staging, old),
					   fmt.tprintf("%s/%s", directory, old),
				   ) !=
				   nil {
					keep_staging = true
				}
			}
			if keep_staging {
				fmt.eprintln("Couldn't restore custom emoji from", staging)
				job.rescan = true
			}
		}
	}
	for entry in entries {
		old := entry.name
		if entry.type != .Regular || old == current || emoji_code(old) != code {continue}
		os.rename(
			fmt.tprintf("%s/%s", directory, old),
			fmt.tprintf("%s/%s", staging, old),
		) or_return
		append(&moved, old)
	}
	os.rename(fmt.tprintf("%s/.next", staging), target) or_return
	published = true
	if len(moved) != 0 || current != name {
		job.retired = make(
			[dynamic]string,
			0,
			len(moved) + int(current != name),
			job.worker_allocator,
		)
		for old in moved {append(&job.retired, strings.clone(old, job.worker_allocator))}
		if current != name {append(&job.retired, strings.clone(current, job.worker_allocator))}
	}
	job.rescan = true
	return nil
}

// ── Custom emoji over the wire ──────────────────────────────────────
//
// NIP-30: a body containing :code: uploads the image as an encrypted
// attachment and tags the message ["emoji", code, url], url being that
// attachment's Blossom locator. The group key encrypts the blob, so the
// url alone reveals nothing; a receiver matches it against the
// message's imeta locators, decrypts that attachment, and draws it
// inline instead of as a file.
// A :code: reaction does the same on its kind-7 (react_custom_emoji);
// receivers find that event for an unknown chip (reaction_emoji_ref).

// Shortcode → texture, filled from received attachments. Session-only:
// every timeline load walks the records again, and media_load caches
// the blob on disk, so a reload costs no network.
remote_emoji_tex: map[string]^rl.Texture2D

// Ids of kind-7s that carried no usable image, so a chip is not
// re-resolved every timeline apply. A later reaction can still supply it.
remote_emoji_missed: map[string]bool

// Shortcode → the "30030:<author>:<d>" set address a received reaction
// named for it (owned keys and values), so the reaction card can link
// and add a set this device doesn't have. Session-only, like the above.
remote_emoji_sets: map[string]string

// The shortcode inside a ":code:" reaction or recent, ok = false for a
// plain emoji.
emoji_shortcode :: proc(emoji: string) -> (code: string, ok: bool) {
	if len(emoji) > 2 && emoji[0] == ':' && emoji[len(emoji) - 1] == ':' {
		return emoji[1:len(emoji) - 1], true
	}
	return "", false
}

// The stored file backing a shortcode, "" when only a builtin (or
// nothing) defines it.
emoji_file_for :: proc(code: string) -> string {
	if slot, found := emoji_file_slot(code); found {return custom_emoji_names[slot]}
	return ""
}

// The address of the NIP-51 set a shortcode's stored file was imported
// from, "" for the user's own files, builtins and sets no naddr can
// address. It rides as the fourth value of the NIP-30 emoji tag, so
// receivers can find and add the set.
@(private)
emoji_set_for :: proc(code: string) -> string {
	name := emoji_file_for(code)
	if name == "" {return ""}
	_, _, coordinate := emoji_source_for(name)
	return emoji_set_address_ok(coordinate) ? coordinate : ""
}

// A NIP-30 emoji tag's optional fourth value: "30030:<author hex>:<d>".
// The d tag is capped at 255 bytes, the most an naddr can carry, so the
// card's link and Add can always address the set.
@(private)
emoji_set_address_ok :: proc(value: string) -> bool {
	PREFIX :: "30030:"
	if !strings.has_prefix(value, PREFIX) || len(value) < len(PREFIX) + 65 {return false}
	author := value[len(PREFIX):][:64]
	return(
		value[len(PREFIX) + 64] == ':' &&
		sticker_hex(author) &&
		len(value) - len(PREFIX) - 65 <= 255 \
	)
}

@(private = "file")
emoji_file_slot :: proc(code: string) -> (int, bool) {
	return custom_emoji_slots[code]
}

@(private)
custom_emoji_index :: proc() {
	clear(&custom_emoji_slots)
	for name, slot in custom_emoji_names {
		code := emoji_code(name)
		if code not_in custom_emoji_slots {custom_emoji_slots[code] = slot}
	}
}

// Distinct shortcodes in a body that this device can ship an image
// for: a user file or a builtin. Received-only codes have no bytes.
emoji_codes_in :: proc(body: string) -> [dynamic]string {
	codes := make([dynamic]string, context.temp_allocator)
	for i := 0; i < len(body); i += 1 {
		if body[i] != ':' {
			continue
		}
		end, tex := shortcode_at(body, i)
		if tex == nil {
			continue
		}
		code := body[i + 1:end - 1]
		i = end - 1
		local := emoji_file_for(code) != ""
		for b in BUILTIN_EMOJI {
			local ||= b.code == code
		}
		if local && !slice.contains(codes[:], code) {
			append(&codes, code)
		}
	}
	return codes
}

// Attachment name and bytes for a shortcode, the same precedence as
// custom_tex_by_code. Both owned by the caller; data == nil when this
// device has no image for the code.
emoji_payload :: proc(code: string) -> (name: string, data: []u8) {
	if file := emoji_file_for(code); file != "" {
		// Keep sends on the artwork selected by the UI until it consumes the
		// publication result. The worker may have moved or replaced this file.
		if g_ui != nil && emoji_save_publishing(g_ui) {
			job := g_ui.emoji_save
			if file == job.previous_name {
				if job.previous_bytes == nil {return "", nil}
				return strings.clone(file), slice.clone(job.previous_bytes)
			}
		}
		bytes, err := os.read_entire_file(
			fmt.tprintf("%s/%s", emoji_dir(), file),
			context.allocator,
		)
		if err != nil {
			return "", nil
		}
		return strings.clone(emoji_basename(file)), bytes
	}
	for b in BUILTIN_EMOJI {
		if b.code == code {
			return fmt.aprintf("%s.png", code), slice.clone(b.png)
		}
	}
	return "", nil
}

// The NIP-30 shortcode an attachment defines: the emoji tag whose url
// is one of the reference's locators, with the set address the tag
// names. "" = an ordinary attachment, or a tag without a valid set.
emoji_tag_code :: proc(
	tags: []marmot.Message_Tag,
	ref: ^marmot.Media_Attachment_Reference,
) -> (
	code, set: string,
) {
	for tag in tags {
		if tag.values_len < 3 || string(tag.values[0]) != "emoji" {
			continue
		}
		url := string(tag.values[2])
		for locator in ref.locators[:ref.locators_len] {
			if string(locator.value) != url {continue}
			if tag.values_len >= 4 && emoji_set_address_ok(string(tag.values[3])) {
				set = string(tag.values[3])
			}
			return string(tag.values[1]), set
		}
	}
	return
}
