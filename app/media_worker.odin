package main

import "core:fmt"
import "core:time"

import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"

import marmot "../marmot"
import "nendo"
import rl "sdlrl"

@(private)
Media_Phase :: enum {
	Prepare,
	Present,
}
@(private)
Media_Kind :: enum {
	File,
	Image,
	Sticker,
	Emoji,
	Mesh,
	Gcode,
	Video,
	Loop,
	Audio,
	Pdf,
	Arc,
	Torrent,
	Text,
	Code,
	Font,
	Nes,
	Original, // an image at full size, decoded only for the lightbox
}
@(private)
MEDIA_WORKERS :: 2
// Longest side of a timeline image texture. A 12-megapixel photo uploaded at
// full size costs 48 MB of texture memory and stalls the frame that draws
// it; tiles are at most a few hundred points wide, so 1280 px still covers
// them at 2x density. The lightbox loads .Original for real pixels.
@(private)
TIMELINE_IMAGE_PX :: 1280
@(private)
Media_Key :: struct {
	key:  string,
	kind: Media_Kind,
}

@(private)
External_Gif :: enum {
	None,
	Automatic,
	Manual,
}

// UI owns the queue and caches. Workers own individual jobs until done;
// only the UI creates textures or publishes views into session caches.
@(private)
Media_Job :: struct {
	mutex:          sync.Mutex,
	done:           bool,
	worker:         ^thread.Thread,
	client:         ^marmot.Client,
	account, group: cstring,
	key:            string,
	msg_id:         string,
	reference:      marmot.Media_Attachment_Reference,
	kind:           Media_Kind,
	color:          rl.Color,
	view:           rawptr,
	image:          rl.Image,
	size:           i64,
	queued_at:      time.Tick,
	external_gif:   External_Gif,
	reactions:      [dynamic]string, // .Emoji: ids of the kind-7s naming `key`
	emoji_set:      string, // that kind-7's emoji set address, "" when it names none
	public_url:     bool, // reaction: may fetch a linked https image (link previews on)
}
@(private)
media_jobs: [dynamic]^Media_Job
@(private)
media_inflight: map[Media_Key]bool

@(private)
media_kind :: proc(name, mime: string) -> Media_Kind {
	lower := strings.to_lower(name, context.temp_allocator)
	if strings.has_suffix(lower, ".svg") {return .Image}
	if is_model_name(lower) || strings.has_prefix(mime, "model/") {return .Mesh}
	if strings.has_suffix(lower, ".gcode") || strings.has_suffix(lower, ".gco") {return .Gcode}
	if strings.has_suffix(lower, ".gif") || mime == "image/gif" {return .Loop}
	// Audio containers such as M4A can arrive with a generic video/mp4 MIME type.
	for ext in ([]string{".mp3", ".ogg", ".flac", ".m4a", ".wav"}) {
		if strings.has_suffix(lower, ext) {return .Audio}
	}
	if is_video_name(lower) || strings.has_prefix(mime, "video/") {return .Video}
	if strings.has_prefix(mime, "audio/") {return .Audio}
	if strings.has_suffix(lower, ".pdf") || mime == "application/pdf" {return .Pdf}
	for ext in ([]string{".zip", ".rar", ".7z", ".tar", ".tgz", ".txz", ".tbz2"}) {
		if strings.has_suffix(lower, ext) {return .Arc}
	}
	if strings.contains(lower, ".tar.") {return .Arc}
	if strings.has_suffix(lower, ".torrent") ||
	   mime == "application/x-bittorrent" {return .Torrent}
	for ext in ([]string{".md", ".markdown"}) {
		if strings.has_suffix(lower, ext) {return .Text}
	}
	if is_code_name(lower) {return .Code}
	if strings.has_suffix(lower, ".ttf") || strings.has_suffix(lower, ".otf") {return .Font}
	if is_nes_name(lower) {return .Nes}
	if strings.has_prefix(mime, "image/") {return .Image}
	return .File
}

@(private)
verified_image_mime :: proc(kind: marmot.Attachment_Kind) -> string {
	mime := verified_attachment_mime(kind)
	return strings.has_prefix(mime, "image/") ? mime : ""
}

@(private)
verified_attachment_mime :: proc(kind: marmot.Attachment_Kind) -> string {
	#partial switch kind {
	case .JPEG:
		return "image/jpeg"
	case .PNG:
		return "image/png"
	case .GIF:
		return "image/gif"
	case .WEBP:
		return "image/webp"
	case .HEIC:
		return "image/heic"
	case .AVIF:
		return "image/avif"
	case .MP4:
		return "video/mp4"
	case .M4A:
		return "audio/mp4"
	case .MP3:
		return "audio/mpeg"
	case .OGG:
		return "audio/ogg"
	case .WAVE:
		return "audio/wav"
	case .PDF:
		return "application/pdf"
	case .PLAIN_TEXT:
		return "text/plain"
	case .ZIP:
		return "application/zip"
	case .APK:
		return "application/vnd.android.package-archive"
	case:
		return "application/octet-stream"
	}
}

@(private)
media_cached :: proc(kind: Media_Kind, key: string) -> (rawptr, bool) {
	switch kind {
	case .Image:
		if v := video_views[Media_Key{key, kind}]; v != nil {return &v.tex, true}
		v, ok := media_textures[key]; return v, ok
	case .Sticker:
		v, ok := media_textures[fmt.tprintf("sticker:%s", key)]; return v, ok
	case .Emoji:
		v, ok := remote_emoji_tex[key]; return v, ok
	case .Mesh:
		v, ok := stl_views[key]; return v, ok
	case .Gcode:
		v, ok := gcode_views[key]; return v, ok
	case .Video, .Loop, .Audio:
		v, ok := video_views[Media_Key{key, kind}]; return v, ok
	case .Pdf:
		v, ok := pdf_views[key]; return v, ok
	case .Arc:
		v, ok := arc_views[key]; return v, ok
	case .Torrent:
		v, ok := tor_views[key]; return v, ok
	case .Text:
		v, ok := txt_views[key]; return v, ok
	case .Code:
		v, ok := code_views[key]; return v, ok
	case .Font:
		v, ok := ttf_views[key]; return v, ok
	case .Nes:
		v, ok := nes_views[key]; return v, ok
	case .Original:
		v, ok := original_textures[key]; return v, ok
	case .File:
		return nil, true
	}
	return nil, false
}

@(private)
media_rejection_text :: proc(kind: marmot.Media_Rejection_Kind) -> string {
	if kind == .UNSUPPORTED_FORMAT {
		return N_("Unsupported attachment format.")
	}
	return N_("Invalid attachment.")
}

// Indices remain source imeta positions, including rejected attachments.
@(private)
media_reference :: proc(
	record: ^marmot.Timeline_Message_Record,
	index: int,
) -> ^marmot.Media_Attachment_Reference {
	if record == nil ||
	   index < 0 ||
	   index >= int(record.media_len) ||
	   record.media[index].tag != .ACCEPTED {
		return nil
	}
	return &record.media[index].body.accepted.reference
}

@(private)
reply_image_load :: proc(
	client: ^marmot.Client,
	account, group: cstring,
	preview: ^marmot.Timeline_Reply_Preview,
) -> string {
	if preview.deleted || preview.invalidation_status != nil {return ""}
	for &outcome in preview.media[:preview.media_len] {
		if outcome.tag != .ACCEPTED {continue}
		ref := &outcome.body.accepted.reference
		name := string(ref.file_name)
		mime := string(ref.media_type)
		if media_kind(name, mime) != .Image {continue}
		if code, _ := emoji_tag_code(preview.tags[:preview.tags_len], ref); code != "" {continue}
		key := ref.plaintext_sha256 != nil ? string(ref.plaintext_sha256) : name
		if _, seen := media_cached(.Image, key); !seen {
			media_enqueue(client, account, group, string(preview.message_id_hex), ref, .Image, key)
		}
		return strings.clone(key)
	}
	return ""
}

@(private)
media_attach :: proc(
	msg: ^Msg_Ui,
	client: ^marmot.Client,
	account, group: cstring,
	outcome: ^marmot.Media_Attachment_Outcome,
	emoji: string, // NIP-30 shortcode this attachment defines, "" otherwise
) {
	// marmot lists outcomes in imeta order with attachment_index equal to
	// the position, so appending keeps slot index = source index.
	if outcome.tag == .REJECTED {
		assert(int(outcome.body.rejected.attachment_index) == len(msg.attachments))
		append(
			&msg.attachments,
			Att_Slot {
				state = .Rejected,
				rejection = media_rejection_text(outcome.body.rejected.rejection.kind),
			},
		)
		return
	}
	assert(int(outcome.body.accepted.attachment_index) == len(msg.attachments))
	ref := &outcome.body.accepted.reference
	name := string(ref.display_name)
	key := ref.plaintext_sha256 != nil ? string(ref.plaintext_sha256) : name
	kind := media_kind(string(ref.file_name), string(ref.media_type))
	if key == msg.sticker.sha && msg.sticker.sha != "" {kind = .Sticker}
	// A NIP-30 emoji asset caches under its shortcode and is drawn by it,
	// never in the row, so its slot needs no loading state.
	cache_key := key
	if emoji != "" {kind, cache_key = .Emoji, emoji}
	slot := Att_Slot {
		name = strings.clone(name != "" ? name : "attachment"),
		key  = strings.clone(key),
		kind = kind,
	}
	view, seen := media_cached(kind, cache_key)
	if kind == .Image || kind == .Loop || kind == .Video {
		dim := string(ref.dim)
		if separator := strings.index_byte(dim, 'x'); separator >= 0 {
			w, w_ok := strconv.parse_int(dim[:separator], 10)
			h, h_ok := strconv.parse_int(dim[separator + 1:], 10)
			if w_ok && h_ok && w > 0 && h > 0 {
				slot.image_size = {f32(w), f32(h)}
				slot.image_aspect = f32(w) / f32(h)
			}
		}
		if ref.thumbhash != nil && (!seen || slot.image_aspect == 0) {
			hash := thumbhash_parse(string(ref.thumbhash))
			if slot.image_aspect == 0 {slot.image_aspect = hash.aspect}
			if !seen && hash.aspect > 0 {
				slot.thumb = new(Thumbhash_Preview)
				slot.thumb.hash = hash
			}
		}
	}
	if !seen {media_enqueue(client, account, group, msg.id, ref, kind, cache_key)}
	if seen || kind == .Emoji {media_ready(&slot, view)}
	append(&msg.attachments, slot)
}

// Resolve a slot from its cache entry. A nil view is a failed download
// or decode; kinds with nothing to decode stay ready without a view.
@(private)
media_ready :: proc(slot: ^Att_Slot, view: rawptr) {
	slot.state = .Ready
	if slot.kind == .File || slot.kind == .Emoji {return}
	if view == nil {
		slot.state = .Failed
		return
	}
	if slot.kind == .Image {
		if animation := video_views[Media_Key{slot.key, .Image}]; animation != nil {
			slot.kind, slot.view = .Loop, animation
			return
		}
	}
	switch slot.kind {
	case .Image, .Sticker:
		slot.view = (^rl.Texture2D)(view)
	case .Mesh:
		slot.view = (^Stl_View)(view)
	case .Gcode:
		slot.view = (^Gcode_View)(view)
	case .Video, .Loop, .Audio:
		slot.view = (^Video_View)(view)
	case .Pdf:
		slot.view = (^Pdf_View)(view)
	case .Arc:
		slot.view = (^Arc_View)(view)
	case .Torrent:
		slot.view = (^Tor_View)(view)
	case .Text:
		slot.view = (^Txt_View)(view)
	case .Code:
		slot.view = (^Code_View)(view)
	case .Font:
		slot.view = (^Ttf_View)(view)
	case .Nes:
		slot.view = (^Nes_View)(view)
	case .File, .Emoji, .Original:
	}
}

@(private)
media_enqueue :: proc(
	client: ^marmot.Client,
	account, group: cstring,
	msg_id: string,
	ref: ^marmot.Media_Attachment_Reference,
	kind: Media_Kind,
	key: string,
) {
	if media_inflight[Media_Key{key, kind}] {return}
	job := new(Media_Job)
	job^ = {
		queued_at = time.tick_now(),
		client    = client,
		account   = strings.clone_to_cstring(string(account)),
		group     = strings.clone_to_cstring(string(group)),
		key       = strings.clone(key),
		msg_id    = strings.clone(msg_id),
		reference = media_ref_clone(ref),
		kind      = kind,
		color     = nendo_color(TEXT),
	}
	media_inflight[Media_Key{job.key, kind}] = true
	append(&media_jobs, job)
}

// A reaction chip showing a :code: this device can't draw fetches the
// image its kind-7 carries: an encrypted attachment (NIP-30 emoji tag +
// imeta), or the https image the tag links when link previews are on.
// One attempt per reaction per session; see remote_emoji_missed.
@(private)
reaction_emoji_enqueue :: proc(
	client: ^marmot.Client,
	account, group: cstring,
	emoji: string,
	reactions: []marmot.Timeline_User_Reaction,
) {
	code, _ := emoji_shortcode(emoji)
	if code in remote_emoji_tex {return}
	job: ^Media_Job
	if media_inflight[Media_Key{code, .Emoji}] {
		for queued in media_jobs {
			if queued.kind == .Emoji &&
			   queued.key == code &&
			   queued.group == group &&
			   queued.worker == nil &&
			   len(queued.reactions) > 0 {job = queued}
		}
		if job == nil {return}
	}
	#reverse for reaction in reactions {
		id := string(reaction.reaction_message_id_hex)
		if string(reaction.emoji) != emoji || id in remote_emoji_missed {continue}
		if job == nil {
			job = new(Media_Job)
			job^ = {
				queued_at  = time.tick_now(),
				client     = client,
				account    = strings.clone_to_cstring(string(account)),
				group      = strings.clone_to_cstring(string(group)),
				key        = strings.clone(code),
				kind       = .Emoji,
				public_url = g_ui != nil && g_ui.prefs.link_previews,
			}
			media_inflight[Media_Key{job.key, .Emoji}] = true
			append(&media_jobs, job)
		}
		if !slice.contains(job.reactions[:], id) {append(&job.reactions, strings.clone(id))}
	}
}

// Deep copy, so a job outlives the timeline page or list it came from.
// media_ref_free releases it.
@(private)
media_ref_clone :: proc(
	ref: ^marmot.Media_Attachment_Reference,
) -> marmot.Media_Attachment_Reference {
	r := ref^
	for field in ([]^cstring{&r.ciphertext_sha256, &r.plaintext_sha256, &r.nonce_hex, &r.file_name, &r.media_type, &r.source_epoch_identity, &r.dim, &r.thumbhash, &r.display_name}) {
		if field^ != nil {field^ = strings.clone_to_cstring(string(field^))}
	}
	locators := make([]marmot.Media_Locator, r.locators_len)
	copy(locators, r.locators[:r.locators_len])
	for &locator in locators {
		locator.kind = strings.clone_to_cstring(string(locator.kind))
		locator.value = strings.clone_to_cstring(string(locator.value))
	}
	r.locators = raw_data(locators)
	return r
}

@(private)
media_ref_free :: proc(r: ^marmot.Media_Attachment_Reference) {
	for value in ([]cstring{r.ciphertext_sha256, r.plaintext_sha256, r.nonce_hex, r.file_name, r.media_type, r.source_epoch_identity, r.dim, r.thumbhash, r.display_name}) {delete(value)}
	for locator in r.locators[:r.locators_len] {
		delete(locator.kind)
		delete(locator.value)
	}
	delete(r.locators[:r.locators_len])
}

// Point a reaction job at its image: the attachment marmot matched to one
// of its kind-7s. Without one, the url of an emoji tag naming job.key comes
// back (a temp copy): a client without encrypted emoji links the image
// itself, as NIP-30 describes.
@(private = "file")
reaction_emoji_ref :: proc(job: ^Media_Job) -> (found: bool, url: string) {
	for id in job.reactions {
		message_id := strings.clone_to_cstring(id, context.temp_allocator)
		record: ^marmot.App_Message_Record
		if marmot.message_by_id(job.client, job.account, job.group, message_id, &record) != .OK ||
		   record == nil {continue}
		defer marmot.app_message_free(record)
		if record.invalidated {continue}
		link, set := reaction_emoji_tag(record.tags[:record.tags_len], job.key)
		if link == "" {continue}
		if job.emoji_set == "" {job.emoji_set = strings.clone(set)}
		if url == "" {url = strings.clone(link, context.temp_allocator)}

		entry: ^marmot.Attachment_Entry
		if marmot.reaction_attachment(job.client, job.account, job.group, message_id, &entry) !=
			   .OK ||
		   entry == nil {continue}
		defer marmot.attachment_entry_free(entry)
		if entry.attachment.tag != .ACCEPTED {continue}
		job.reference = media_ref_clone(&entry.attachment.body.accepted.reference)
		job.msg_id = strings.clone(id)
		return true, url
	}
	return
}

@(private)
reaction_emoji_tag :: proc(tags: []marmot.Message_Tag, code: string) -> (url, set: string) {
	for tag in tags {
		if tag.values_len < 3 ||
		   string(tag.values[0]) != "emoji" ||
		   string(tag.values[1]) != code {continue}
		if tag.values_len >= 4 && emoji_set_address_ok(string(tag.values[3])) {
			set = string(tag.values[3])
		}
		return string(tag.values[2]), set
	}
	return
}

// Animated WebP (VP8X with the animation flag) cannot use the still-image
// decoder; it plays through mpv instead.
@(private)
webp_animated :: proc(bytes: []u8) -> bool {
	return(
		len(bytes) >= 30 &&
		string(bytes[:4]) == "RIFF" &&
		string(bytes[8:16]) == "WEBPVP8X" &&
		bytes[20] & 2 != 0 \
	)
}

@(private)
media_worker :: proc(t: ^thread.Thread) {
	timing_start := time.tick_now()
	defer local_timing_end(.media_prepare, timing_start)
	context.allocator = reload_allocator()
	job := (^Media_Job)(t.data)
	local_timing_end(.media_queue_wait, job.queued_at)
	defer free_all(context.temp_allocator)
	defer {
		sync.lock(&job.mutex)
		job.done = true
		sync.unlock(&job.mutex)
		frame_wake()
	}
	bytes: []u8
	if job.external_gif != .None {
		buffer := make([]u8, GIF_BYTES_LIMIT, context.temp_allocator)
		n := wn_https_get(
			strings.clone_to_cstring(job.key, context.temp_allocator),
			raw_data(buffer),
			uint(len(buffer)),
			HTTPS_TIMEOUT_MS,
		)
		if n <= 0 || !gif_valid(buffer[:n]) {return}
		bytes = slice.clone(buffer[:n])
	} else {
		if len(job.reactions) > 0 {
			found, url := reaction_emoji_ref(job)
			if !found {
				// A linked public image is fetched like a link preview, and
				// sniffed and size-checked like an emoji set's art.
				if !job.public_url || !strings.has_prefix(url, "https://") {return}
				buffer := make([]u8, EMOJI_ASSET_LIMIT, context.temp_allocator)
				n := wn_https_get(
					strings.clone_to_cstring(url, context.temp_allocator),
					raw_data(buffer),
					uint(len(buffer)),
					HTTPS_TIMEOUT_MS,
				)
				if n <= 0 || int(n) > len(buffer) {return}
				job.image, _ = emoji_asset_image(buffer[:n])
				return
			}
		}
		ok: bool
		bytes, ok = media_load(job.client, job.account, job.group, job.msg_id, &job.reference)
		if !ok {return}
	}
	decode_start := time.tick_now()
	defer local_timing_end(.media_decode, decode_start)
	job.size = i64(len(bytes))
	defer delete(bytes)
	name := strings.to_lower(string(job.reference.file_name), context.temp_allocator)
	switch job.kind {
	case .Sticker:
		job.image = image_fit(sticker_image(bytes), STICKER_PX)
	case .Image:
		if webp_animated(bytes) {
			job.view = video_view_make(bytes, .Loop, .Prepare)
			bytes = nil
			break
		}
		// An SVG attachment draws at the tile's size; the lightbox's
		// .Original draws it at the largest edge wn-image allows.
		job.image = image_fit(
			rl.LoadImageFromMemory(
				"",
				raw_data(bytes),
				i32(len(bytes)),
				vector_edge = TIMELINE_IMAGE_PX,
			),
			TIMELINE_IMAGE_PX,
		)
	case .Original:
		job.image = rl.LoadImageFromMemory(
			"",
			raw_data(bytes),
			i32(len(bytes)),
			vector_edge = rl.IMAGE_VECTOR_MAX,
		)
	case .Emoji:
		job.image = rl.LoadImageFromMemory("", raw_data(bytes), i32(len(bytes)))
	case .Font:
		job.image = rl.FontSpecimen(bytes, SPECIMEN_LINES, SPECIMEN_SIZES, job.color, 640)
	case .Mesh:
		job.view = model_view_make(name, bytes)
	case .Gcode:
		if segs, parsed := parse_gcode(bytes); parsed {job.view = gcode_view_make(segs)}
	case .Video, .Loop, .Audio:
		mode: Video_Mode = job.kind == .Audio ? .Audio : (job.kind == .Loop ? .Loop : .Clip)
		job.view = video_view_make(bytes, mode, .Prepare)
		bytes = nil // the view owns the stream
	case .Pdf:
		job.view = pdf_view_make(bytes, .Prepare)
	case .Arc:
		arc := arc_view_make(bytes)
		if arc != nil {
			arc.nes = nes_from_arc(arc)
			bytes = nil
		}
		job.view = arc
	case .Torrent:
		job.view = tor_view_make(bytes)
	case .Text:
		job.view = txt_view_make(string(bytes))
	case .Code:
		job.view = code_view_make(name, string(bytes))
	case .Nes:
		job.view = nes_view_make(bytes)
		if job.view != nil {bytes = nil}
	case .File:
	}
}

@(private)
media_publish :: proc(job: ^Media_Job) {
	timing_start := time.tick_now()
	defer local_timing_end(.media_apply, timing_start)
	// A reaction names its set even when its image never arrives.
	if job.emoji_set != "" {
		if old, found := remote_emoji_sets[job.key]; found {
			delete(old)
			remote_emoji_sets[job.key] = job.emoji_set
		} else {
			remote_emoji_sets[strings.clone(job.key)] = job.emoji_set
		}
		job.emoji_set = ""
	}
	// A sticker's display finish must not replace an ordinary photo's texture.
	key := job.kind == .Sticker ? fmt.aprintf("sticker:%s", job.key) : strings.clone(job.key)
	switch job.kind {
	case .Image, .Sticker, .Emoji, .Original:
		if job.kind == .Image && job.view != nil {
			view := (^Video_View)(job.view)
			view.tex = rl.CreateStreamTexture(view.w, view.h)
			video_views[Media_Key{key, job.kind}] = view
			break
		}
		tex :=
			job.kind == .Sticker ? sticker_texture_load(job.image) : rl.LoadTextureFromImage(job.image)
		view: ^rl.Texture2D
		if tex.width > 0 {view = new(rl.Texture2D); view^ = tex}
		switch {
		case len(job.reactions) > 0 && view == nil:
			for id in job.reactions {
				if id not_in remote_emoji_missed {remote_emoji_missed[strings.clone(id)] = true}
			}
			delete(key)
		case job.kind == .Emoji:
			remote_emoji_tex[key] = view
		case job.kind == .Original:
			original_textures[key] = view
		case:
			media_textures[key] = view
		}
		rl.UnloadImage(job.image)
	case .Font:
		ttf_views[key] = ttf_view_from_image(job.image)
	case .Mesh:
		stl_views[key] = (^Stl_View)(job.view)
	case .Gcode:
		gcode_views[key] = (^Gcode_View)(job.view)
	case .Video, .Loop, .Audio:
		view := (^Video_View)(job.view)
		if view != nil {view.tex = rl.CreateStreamTexture(view.w, view.h)}
		video_views[Media_Key{key, job.kind}] = view
	case .Pdf:
		view := (^Pdf_View)(job.view)
		if view != nil && view.failed {pdf_view_free(view); view = nil}
		if view !=
		   nil {view.tex = rl.LoadTextureFromImage(rl.Image{data = raw_data(view.pix), width = view.w, height = view.h})}
		pdf_views[key] = view
	case .Arc:
		arc_views[key] = (^Arc_View)(job.view)
	case .Torrent:
		tor_views[key] = (^Tor_View)(job.view)
	case .Text:
		txt_views[key] = (^Txt_View)(job.view)
	case .Code:
		code_views[key] = (^Code_View)(job.view)
	case .Nes:
		nes_views[key] = (^Nes_View)(job.view)
	case .File:
	}
	if _, exists := blob_sizes[job.key]; !exists {blob_sizes[strings.clone(job.key)] = job.size}
}

@(private)
media_job_free :: proc(job: ^Media_Job) {
	delete(job.account)
	delete(job.group)
	delete(job.msg_id)
	media_ref_free(&job.reference)
	delete_key(&media_inflight, Media_Key{job.key, job.kind})
	delete(job.key)
	delete(job.emoji_set)
	for id in job.reactions {delete(id)}
	delete(job.reactions)
	free(job)
}

@(private = "file")
row_has_emoji :: proc(msg: ^Msg_Ui, token: string) -> bool {
	if strings.contains(msg.body, token) || strings.contains(msg.reply_text, token) {
		return true
	}
	for &block in msg.blocks {
		if strings.contains(block.text, token) {
			return true
		}
		for row in block.cells {
			for cell in row {
				if strings.contains(cell, token) {
					return true
				}
			}
		}
	}
	return false
}

@(private)
media_drain :: proc(ui: ^Ui_State) {
	at_bottom := false
	if ui.selected >= 0 && ui.selected < len(ui.chats) && nendo.current_context() != nil {
		if data := nendo.scroll(nendo.id("Timeline")); data.found {
			at_bottom = data.position.y <= -max(data.content.height - data.viewport.height, 0) + 1
		}
	}
	active := 0
	// A full-size photo's texture upload costs several milliseconds, so publish
	// one finished job per frame and wake the next frame for the rest.
	published := false
	for i := len(media_jobs) - 1; i >= 0; i -= 1 {
		job := media_jobs[i]
		if job.worker == nil {
			// The setting may have changed while this automatic load waited its turn.
			if job.external_gif == .Automatic && !ui.prefs.auto_load_gifs {
				media_job_free(job)
				ordered_remove(&media_jobs, i)
			}
			continue
		}
		sync.lock(&job.mutex)
		done := job.done
		sync.unlock(&job.mutex)
		if !done {active += 1; continue}
		if published {
			active += 1
			frame_wake()
			continue
		}
		published = true
		thread.join(job.worker)
		thread.destroy(job.worker)
		media_publish(job)
		view, _ := media_cached(job.kind, job.key)
		emoji_token := job.kind == .Emoji && view != nil ? fmt.tprintf(":%s:", job.key) : ""
		if emoji_token != "" {
			wrap_flush = true
		}
		for &msg in ui.messages {
			if emoji_token != "" && row_has_emoji(&msg, emoji_token) {
				msg.row_measure = {}
				ui.scroll_pending ||= at_bottom
			}
			if job.external_gif != .None && giphy_message_url(msg.body) == job.key {
				msg.row_measure = {}
				ui.scroll_pending ||= at_bottom
			}
			if job.kind == .Image && msg.reply_image == job.key {
				msg.row_measure = {}
				ui.scroll_pending ||= at_bottom
			}
			// Several slots, in one message or many, can borrow one view.
			for &slot in msg.attachments {
				if slot.state != .Loading ||
				   slot.kind != job.kind ||
				   slot.key != job.key {continue}
				media_ready(&slot, view)
				msg.row_measure = {}
				ui.scroll_pending ||= at_bottom
			}
		}
		media_job_free(job)
		ordered_remove(&media_jobs, i)
	}
	for job in media_jobs {
		if active >= MEDIA_WORKERS {break}
		if job.worker != nil {continue}
		job.worker = thread.create(media_worker)
		job.worker.data = job
		thread.start(job.worker)
		active += 1
	}
}

// Called after runtime shutdown aborts downloads, before freeing its client.
@(private)
media_stop :: proc() {
	for job in media_jobs {
		if job.worker != nil {
			thread.join(job.worker)
			thread.destroy(job.worker)
			media_publish(job)
		}
		media_job_free(job)
	}
	clear(&media_jobs)
}
